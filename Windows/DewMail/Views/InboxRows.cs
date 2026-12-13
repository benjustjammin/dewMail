using DewMail.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace DewMail.Views;

/// What the inbox list shows, flattened for a virtualising list: a section's heading, then its rows (each drawing its
/// own part of the section's white card). `Signature` is everything a row shows, so an unchanged row is left alone.
public abstract record ListItem(string Key);
public sealed record HeadingItem(string Title, bool Starred, bool First) : ListItem("h:" + Title);
public sealed record RowItem(MailThread Thread, bool First, bool Last, bool Open, bool HideDivider, string Signature) : ListItem("r:" + Thread.Id)
{
    // Rows compare by what they show (the thread object itself is shared and changes in place).
    public bool Equals(RowItem? other) => other is not null && Key == other.Key && First == other.First && Last == other.Last
                                          && Open == other.Open && HideDivider == other.HideDivider && Signature == other.Signature;
    public override int GetHashCode() => HashCode.Combine(Key, Signature);
}

/// Makes and reuses the list's elements: only the rows on screen exist, and a row scrolled away is reused for the next.
public sealed class InboxElementFactory(MailStore store, InboxView inbox) : IElementFactory
{
    readonly Stack<RowView> rows = new();
    readonly Stack<HeadingView> headings = new();

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        switch (args.Data)
        {
            case RowItem row:
                var view = rows.Count > 0 ? rows.Pop() : new RowView(store, inbox);
                view.Show(row);
                return view.Root;
            case HeadingItem heading:
                var head = headings.Count > 0 ? headings.Pop() : new HeadingView();
                head.Show(heading);
                return head.Root;
        }
        return new Border();
    }

    public void RecycleElement(ElementFactoryRecycleArgs args)
    {
        switch ((args.Element as FrameworkElement)?.Tag)
        {
            case RowView row: rows.Push(row); break;
            case HeadingView heading: headings.Push(heading); break;
        }
    }
}

/// A section's heading ("Today", "★ Starred").
public sealed class HeadingView
{
    public StackPanel Root { get; } = new() { Orientation = Orientation.Horizontal, Spacing = 5 };
    readonly FontIcon star = Theme.Icon(Glyphs.StarFill, 10.5, Theme.Orange);
    readonly TextBlock title = Theme.Label("", 11.5, FontWeights.Medium, Theme.Secondary);

    public HeadingView()
    {
        Root.Tag = this;
        Root.Children.Add(star);
        Root.Children.Add(title);
    }

    public void Show(HeadingItem item)
    {
        star.Visibility = item.Starred ? Visibility.Visible : Visibility.Collapsed;
        title.Text = item.Title;
        title.Foreground = Theme.Secondary;
        Root.Padding = new Thickness(4, item.First ? 0 : 14, 0, 5);
    }
}

/// One conversation (the Mac's InboxRow): ring avatar, sender with message count and time; then the read-status drop,
/// the subject and a line of the latest message. Unread ones are bold and full strength (with a blue time); read ones
/// are lighter. Built once and updated in place as it's reused for other conversations.
public sealed class RowView
{
    readonly MailStore store;
    readonly InboxView inbox;
    public Border Root { get; }
    readonly Grid row;
    readonly Grid avatarSlot = new() { Width = 30, Height = 30, VerticalAlignment = VerticalAlignment.Top };
    readonly TextBlock name = Theme.Label("", 13);
    readonly Border count;
    readonly TextBlock countText = Theme.Label("", 10.5, FontWeights.SemiBold);
    readonly FontIcon clip = Theme.Icon(Glyphs.Attach, 11);
    readonly TextBlock time = Theme.Label("", 11.5);
    readonly FontIcon star = Theme.Icon(Glyphs.Star, 11.5);
    readonly StackPanel markers = new() { Orientation = Orientation.Horizontal };
    readonly TextBlock text = new() { FontFamily = Theme.Text, FontSize = Theme.Size(13), TextTrimming = TextTrimming.CharacterEllipsis,
        TextWrapping = TextWrapping.NoWrap, MaxLines = 1, VerticalAlignment = VerticalAlignment.Center };
    readonly Run subject = new(), snippet = new();
    readonly Rectangle divider = new() { Height = 1, Margin = new Thickness(56, 0, 0, 0), VerticalAlignment = VerticalAlignment.Bottom };
    RowItem? item;
    bool hovering;
    string? avatarFor;

    public RowView(MailStore store, InboxView inbox)
    {
        this.store = store;
        this.inbox = inbox;
        row = new Grid { ColumnSpacing = 10, Padding = new Thickness(16, 10, 16, 10) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(30) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.Children.Add(avatarSlot);

        var lines = new StackPanel { Spacing = 2 };
        Grid.SetColumn(lines, 1);
        row.Children.Add(lines);

        // Line 1: who, how many, (paperclip) time, star.
        var top = new Grid { ColumnSpacing = 6 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(name);
        count = new Border
        {
            CornerRadius = new CornerRadius(8), MinHeight = 16, Padding = new Thickness(5, 0, 5, 0),
            VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left, Child = countText,
        };
        Grid.SetColumn(count, 1);
        top.Children.Add(count);
        var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        trailing.Children.Add(clip);
        trailing.Children.Add(time);
        // Always the same slot at the end of the row, so stars line up whatever the time says.
        star.Width = 14;
        trailing.Children.Add(Parts.Plain(star, () => { if (item != null) store.ToggleStar(item.Thread.Id); }, "Star (S)"));
        Grid.SetColumn(trailing, 2);
        top.Children.Add(trailing);
        lines.Children.Add(top);

        // Line 2: draft or scheduled marker, drop, the subject, then the start of the latest email.
        var second = new Grid();
        second.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        second.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        second.Children.Add(markers);
        text.Inlines.Add(subject);
        text.Inlines.Add(snippet);
        Grid.SetColumn(text, 1);
        second.Children.Add(text);
        lines.Children.Add(second);

        var body = new Grid();
        body.Children.Add(row);
        body.Children.Add(divider);
        Root = new Border { Child = body, Tag = this };

        row.PointerEntered += (_, _) => { hovering = true; Hover(); if (item != null) inbox.HoveredID = item.Thread.Id; };
        row.PointerExited += (_, _) => { hovering = false; Hover(); if (item != null && inbox.HoveredID == item.Thread.Id) inbox.HoveredID = null; };
        row.Tapped += (_, e) =>
        {
            if (item == null || e.OriginalSource is DependencyObject source && IsInButton(source)) return;
            store.ToggleOpen(item.Thread);
        };
        // The right-click menu, made when it opens (for whichever conversation the row shows then).
        var menu = new MenuFlyout();
        menu.Opening += (_, _) => FillMenu(menu);
        row.ContextFlyout = menu;
    }

    bool IsInButton(DependencyObject element)
    {
        for (var node = element; node != null && node != row; node = VisualTreeHelper.GetParent(node))
            if (node is Button) return true;
        return false;
    }

    /// Shows a conversation (a new one, or the same one changed).
    public void Show(RowItem next)
    {
        item = next;
        var thread = next.Thread;
        var unread = thread.IsUnread;
        var person = thread.Correspondent;

        // The card: rounded at the top of its section and at the bottom, with a faint edge all round.
        Root.Background = Theme.Card;
        Root.CornerRadius = new CornerRadius(next.First ? 12 : 0, next.First ? 12 : 0, next.Last ? 12 : 0, next.Last ? 12 : 0);
        Root.BorderBrush = Theme.CardEdge;
        Root.BorderThickness = new Thickness(1, next.First ? 1 : 0, 1, next.Last ? 1 : 0);
        row.CornerRadius = Root.CornerRadius;
        divider.Fill = Theme.Divider;
        divider.Visibility = next.Last || next.HideDivider ? Visibility.Collapsed : Visibility.Visible;

        // In All Inboxes, a dot in the account's colour on the avatar.
        var dotColor = store.AccountFilter == null ? store.AccountColor(thread.Id) : null;
        if (avatarFor != person.Email + person.Name + dotColor)
        {
            avatarFor = person.Email + person.Name + dotColor;
            avatarSlot.Children.Clear();
            avatarSlot.Children.Add(Parts.Avatar(person));
            if (AccountViews.AvatarDot(store, thread.Id) is { } dot) avatarSlot.Children.Add(dot);
        }
        name.Text = person.DisplayName;
        name.FontWeight = unread ? FontWeights.Bold : FontWeights.Normal;
        name.Foreground = unread ? Theme.Primary : Theme.PrimaryFaded(0.72);
        count.Visibility = thread.Messages.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        count.Background = Theme.Chip;
        countText.Text = thread.Messages.Count.ToString();
        countText.Foreground = Theme.Secondary;
        clip.Visibility = thread.HasAttachments ? Visibility.Visible : Visibility.Collapsed;
        clip.Foreground = Theme.Secondary;
        time.Text = Format.ListTime(thread.Date);
        time.FontWeight = unread ? FontWeights.SemiBold : FontWeights.Normal;
        time.Foreground = unread ? Theme.Blue : Theme.Secondary;
        star.Glyph = thread.IsStarred ? Glyphs.StarFill : Glyphs.Star;
        star.Foreground = thread.IsStarred ? Theme.Orange : Theme.Secondary;

        markers.Children.Clear();
        // A reply waiting: scheduled (blue) or a draft (red).
        if (store.ShowDraftsInList && store.ScheduledIn(thread.Id).Count > 0)
        {
            var scheduled = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, Margin = new Thickness(0, 0, 5, 0) };
            scheduled.Children.Add(Theme.Icon(Glyphs.Clock, 10.5, Theme.Blue));
            scheduled.Children.Add(Theme.Label("Scheduled", 11.5, FontWeights.SemiBold, Theme.Blue));
            markers.Children.Add(scheduled);
        }
        else if (store.ShowDraftsInList && store.DraftsIn(thread.Id).Count > 0)
        {
            var draft = Theme.Label("Draft", 11.5, FontWeights.SemiBold, new SolidColorBrush(Theme.WithOpacity(Theme.Red.Color, 0.85)));
            draft.Margin = new Thickness(0, 0, 5, 0);
            markers.Children.Add(draft);
        }
        if (thread.Tracking is { } tracking)
        {
            var drop = Parts.ReadDrop(tracking);
            drop.Margin = new Thickness(0, 0, 5, 0);
            markers.Children.Add(drop);
        }

        subject.Text = thread.Subject;
        subject.FontWeight = unread ? FontWeights.SemiBold : FontWeights.Normal;
        subject.Foreground = unread ? Theme.Primary : Theme.PrimaryFaded(0.62);
        var line = thread.Snippet;
        snippet.Text = "  " + (line.Length > 300 ? line[..300] : line);
        snippet.Foreground = unread ? Theme.Secondary : Theme.SecondaryFaded;
        Hover();
    }

    void Hover()
    {
        if (item == null) return;
        row.Background = item.Open ? Theme.OpenRow : hovering ? Theme.Hover : Theme.Transparent;
        star.Opacity = hovering || item.Thread.IsStarred ? 1 : 0;
    }

    void FillMenu(MenuFlyout menu)
    {
        menu.Items.Clear();
        if (item == null) return;
        var thread = item.Thread;
        void Add(string label, string glyph, Action action)
        {
            var entry = new MenuFlyoutItem { Text = label, Icon = new FontIcon { Glyph = glyph } };
            entry.Click += (_, _) => action();
            menu.Items.Add(entry);
        }
        if (store.CanReplyAll(thread)) Add("Reply All", Glyphs.ReplyAll, () => store.Compose(thread, all: true));
        Add("Forward", Glyphs.Forward, () => _ = store.ForwardAsync(thread));
        menu.Items.Add(new MenuFlyoutSeparator());
        Add(thread.IsStarred ? "Unstar" : "Star", Glyphs.Star, () => store.ToggleStar(thread.Id));
        Add(thread.IsUnread ? "Mark as Read" : "Mark as Unread", Glyphs.Unread, () => store.ToggleRead(thread.Id));
        var (archive, archiveGlyph) = store.ArchiveLabel(thread);
        Add(archive, archiveGlyph, () => store.Archive(thread.Id));
        if (!thread.IsSpam && !thread.IsInBin) Add("Report Spam", Glyphs.Spam, () => store.ReportSpam(thread.Id));
        // Mute and Block: whoever wrote its newest email from someone else.
        if (store.LastSender(thread) is { } sender)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            SenderMenu.Add(menu, store, sender, () => Root.XamlRoot);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        Add(store.DeleteLabel(thread), Glyphs.Delete, () => store.Delete(thread.Id));
    }

    /// Everything a row shows, so a row whose conversation hasn't changed isn't redrawn.
    public static string SignatureOf(MailStore store, MailThread t) => string.Join("|", t.Subject, t.Messages.Count, t.Latest.Id,
        t.IsUnread, t.IsStarred, t.HasAttachments, t.Correspondent.Email, t.Correspondent.Name, Format.ListTime(t.Date),
        t.Tracking?.Status, t.Tracking?.Events?.Count, t.Tracking?.Opens, store.ShowDraftsInList && store.ScheduledIn(t.Id).Count > 0,
        store.ShowDraftsInList && store.DraftsIn(t.Id).Count > 0, Theme.IsDark, TextScale.Factor);
}
