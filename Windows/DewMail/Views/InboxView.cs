using DewMail.Model;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace DewMail.Views;

/// The inbox: a blend of Newton (tabs, ring avatars, slim rows) and Orvia (the title with a one-line summary, soft
/// cards on a warm background, a black Compose). Grouped by day, with Starred first. Built in code from the store and
/// rebuilt when it changes (as SwiftUI does), keeping the scroll position.
public sealed class InboxView
{
    readonly MailStore store;
    readonly Action onCompose;
    public ScrollViewer Root { get; }
    readonly StackPanel content;
    /// The title, tabs, filters and Drafts' own sections: small, so simply rebuilt.
    readonly StackPanel header = new() { Spacing = 14 };
    /// The conversations: only the rows on screen exist, and they're reused as it scrolls (see InboxRows.cs).
    readonly ItemsRepeater list;
    readonly System.Collections.ObjectModel.ObservableCollection<ListItem> items = [];
    /// Older emails, or what to say when there's nothing.
    readonly StackPanel footer = new();
    /// The row under the pointer: single-key shortcuts act on it (else on the open conversation), as on the Mac.
    public string? HoveredID { get; set; }

    public InboxView(MailStore store, Action onCompose)
    {
        this.store = store;
        this.onCompose = onCompose;
        list = new ItemsRepeater
        {
            ItemsSource = items,
            Layout = new StackLayout { Spacing = 0 },
            ItemTemplate = new InboxElementFactory(store, this),
            VerticalCacheLength = 1,   // a screen's worth either side, ready for scrolling
        };
        content = new StackPanel { Spacing = 14, Padding = new Thickness(22, 10, 22, 30) };
        content.Children.Add(header);
        content.Children.Add(list);
        content.Children.Add(footer);
        Root = new ScrollViewer
        {
            Content = content,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        // Older emails come in as the bottom scrolls into view.
        Root.ViewChanged += (_, _) =>
        {
            if (store.CanLoadMore && !store.IsLoadingMore && Root.VerticalOffset > Root.ScrollableHeight - 300) _ = store.LoadMoreAsync();
        };
    }

    /// The text size changed: rows made at the old size are let go, and the list is drawn again with new ones.
    public void ResetRows()
    {
        items.Clear();
        list.ItemTemplate = new InboxElementFactory(store, this);
    }

    public void Render()
    {
        var paneOpen = store.Selected != null;
        // On its own the list keeps to a comfortable width; beside an open conversation it fills its side.
        content.MaxWidth = paneOpen ? double.PositiveInfinity : 980;
        content.HorizontalAlignment = paneOpen ? HorizontalAlignment.Stretch : HorizontalAlignment.Center;
        content.Width = double.NaN;
        header.Children.Clear();
        header.Children.Add(TitleRow(paneOpen));
        if (store.IsShowingSearch) header.Children.Add(SearchFilters());
        if (store.Error is { } error) header.Children.Add(ErrorBar(error));
        if (store.Mailbox == Mailbox.Drafts && store.SearchResults == null)
        {
            if (store.ShownScheduled.Count > 0) header.Children.Add(ScheduledSection());
            if (store.ShownDrafts.Count > 0) header.Children.Add(DraftsSection());
        }

        var sections = store.Sections;
        Update(Flatten(sections));

        footer.Children.Clear();
        if (store.CanLoadMore && sections.Count > 0)
        {
            FrameworkElement more = store.IsLoadingMore
                ? new ProgressRing { IsActive = true, Width = 18, Height = 18, Margin = new Thickness(0, 4, 0, 0) }
                : Parts.Plain(Theme.Label("Older emails", 12, FontWeights.Medium, Theme.Blue), () => _ = store.LoadMoreAsync());
            more.HorizontalAlignment = HorizontalAlignment.Center;
            footer.Children.Add(more);
        }
        if (sections.Count == 0)
        {
            if (store.Mailbox == Mailbox.Drafts && store.SearchResults == null)
            {
                if (store.ShownScheduled.Count == 0 && store.ShownDrafts.Count == 0)
                    footer.Children.Add(Empty(Glyphs.Document, "No drafts", "What you're writing is saved here (and in Gmail) as you go."));
            }
            else if (store.SearchProblem is { } problem)
                footer.Children.Add(Empty(Glyphs.Search, "Search didn't work", problem));
            else if (store.SearchResults != null)
                footer.Children.Add(Empty(Glyphs.Search, store.IsSearching ? "Searching…" : "No results", null));
            else if (!store.IsLoading)
                footer.Children.Add(store.Mailbox == Mailbox.Inbox ? Empty(Glyphs.CheckCircle, "All done", null)
                    : Empty(store.Mailbox.Glyph().Outline, "Nothing here", null));
        }
    }

    /// The sections as one list of headings and rows.
    List<ListItem> Flatten(List<MailStore.Section> sections)
    {
        var flat = new List<ListItem>();
        for (var s = 0; s < sections.Count; s++)
        {
            var section = sections[s];
            flat.Add(new HeadingItem(section.Title, section.IsStarred, s == 0));
            for (var i = 0; i < section.Threads.Count; i++)
            {
                var thread = section.Threads[i];
                var next = i + 1 < section.Threads.Count ? section.Threads[i + 1].Id : null;
                // No line under the open row or above it, as on the Mac.
                var hide = store.SelectedID == thread.Id || (next != null && store.SelectedID == next);
                flat.Add(new RowItem(thread, i == 0, i == section.Threads.Count - 1, store.SelectedID == thread.Id, hide,
                    RowView.SignatureOf(store, thread)));
            }
        }
        return flat;
    }

    /// Brings the list up to date with as few changes as possible: unchanged rows stay as they are, so only the ones
    /// that really changed are redrawn (and nothing is rebuilt on a refresh that changed nothing).
    void Update(List<ListItem> fresh)
    {
        // A different list (another mailbox, a search): start again rather than shuffle every row.
        var shared = fresh.Select(i => i.Key).Intersect(items.Select(i => i.Key)).Count();
        if (items.Count > 0 && shared < Math.Min(items.Count, fresh.Count) / 2)
        {
            items.Clear();
            foreach (var item in fresh) items.Add(item);
            return;
        }
        for (var i = 0; i < fresh.Count; i++)
        {
            if (i < items.Count && items[i].Equals(fresh[i])) continue;
            // The same item a little further down (others were removed above it): drop those.
            var later = -1;
            for (var j = i + 1; j < Math.Min(items.Count, i + 8); j++)
                if (items[j].Key == fresh[i].Key) { later = j; break; }
            if (later > 0)
            {
                for (var k = later - 1; k >= i; k--) items.RemoveAt(k);
                if (!items[i].Equals(fresh[i])) items[i] = fresh[i];
                continue;
            }
            // A new one here (arrived at the top), or the same one changed.
            if (i < items.Count && items[i].Key == fresh[i].Key) items[i] = fresh[i];
            else items.Insert(i, fresh[i]);
        }
        while (items.Count > fresh.Count) items.RemoveAt(items.Count - 1);
    }

    /// "Inbox", the one-line summary, sync status, the actions and Compose; the mailboxes beneath.
    FrameworkElement TitleRow(bool paneOpen)
    {
        var stack = new StackPanel { Spacing = 14, Padding = new Thickness(4, 6, 4, 0) };
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var titles = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        var title = Theme.Label(store.SearchResults != null ? "Search" : store.Mailbox.Title(), 28, FontWeights.Bold, display: true);
        title.CharacterSpacing = -15;
        titles.Children.Add(title);
        var summaryRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (store.SearchResults == null && AccountViews.Switcher(store) is { } switcher) summaryRow.Children.Add(switcher);
        summaryRow.Children.Add(Theme.Label(store.Summary, 12.5, color: Theme.Secondary));
        if (!store.IsSignedIn && !MailStore.SampleOnly)
            summaryRow.Children.Add(Parts.Plain(Theme.Label("Sign in with Google", 12, FontWeights.Medium, Theme.Blue), () => _ = store.SignInAsync()));
        titles.Children.Add(summaryRow);
        row.Children.Add(titles);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        if (!paneOpen && store.LastSynced is { } synced) actions.Children.Add(SyncStatus(synced));
        actions.Children.Add(TitleActions());
        actions.Children.Add(ComposeButton(large: !paneOpen));
        Grid.SetColumn(actions, 1);
        row.Children.Add(actions);
        stack.Children.Add(row);
        stack.Children.Add(MailboxTabs());
        return stack;
    }

    FrameworkElement SyncStatus(DateTimeOffset synced)
    {
        var ok = store.Error == null && store.Status == null;
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        panel.Children.Add(new Ellipse { Width = 6, Height = 6, Fill = ok ? Theme.Green : Theme.Orange, VerticalAlignment = VerticalAlignment.Center });
        panel.Children.Add(Theme.Label(store.Status ?? (store.IsLoading ? "Syncing…" : "Synced " + Format.Time(synced)), 11.5,
            color: store.Status == null ? Theme.Secondary : Theme.Orange));
        return panel;
    }

    /// Refresh, mark all read, and the more-mailboxes menu, in a white capsule.
    FrameworkElement TitleActions()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        var refresh = Parts.IconButton(Glyphs.Refresh, "Refresh (F5)", () => _ = store.RefreshAsync());
        if (store.IsLoading) refresh.Opacity = 0.45;
        row.Children.Add(refresh);
        row.Children.Add(new Rectangle { Width = 1, Height = 16, Fill = Theme.Divider, Margin = new Thickness(3, 0, 3, 0) });
        row.Children.Add(Parts.IconButton(Glyphs.CheckCircle, "Mark all as read", store.MarkAllRead));
        var more = Parts.IconButton(Glyphs.Tag, "Labels, Spam and Bin", () => { });
        more.Flyout = MoreMailboxes();
        row.Children.Add(more);
        return new Border
        {
            Height = 40, Padding = new Thickness(6, 0, 6, 0), CornerRadius = new CornerRadius(20),
            Background = Theme.Card, BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1), Child = row,
        };
    }

    MenuFlyout MoreMailboxes()
    {
        var menu = new MenuFlyout();
        foreach (var label in store.Labels)
        {
            var item = new MenuFlyoutItem { Text = label.Name, Icon = new FontIcon { Glyph = Glyphs.Tag } };
            item.Click += (_, _) => store.SearchText = label.Query;
            menu.Items.Add(item);
        }
        if (store.Labels.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
        foreach (var box in new[] { Mailbox.Spam, Mailbox.Trash })
        {
            var item = new MenuFlyoutItem { Text = box.Title(), Icon = new FontIcon { Glyph = box.Glyph().Outline } };
            item.Click += (_, _) => store.Show(box);
            menu.Items.Add(item);
        }
        return menu;
    }

    /// Black Compose with its key, Orvia's one touch kept.
    FrameworkElement ComposeButton(bool large)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(Theme.Icon(Glyphs.Compose, large ? 14 : 13, Theme.ComposeText));
        if (large)
        {
            row.Children.Add(Theme.Label("Compose", 14, FontWeights.SemiBold, Theme.ComposeText));
        }
        if (large && store.ShowKeyHints)
        {
            var cap = Theme.ComposeText.Color;
            row.Children.Add(Parts.KeyHint("C", new SolidColorBrush(Theme.WithOpacity(cap, 0.75)), new SolidColorBrush(Theme.WithOpacity(cap, 0.16))));
        }
        var pill = new Border
        {
            Height = 40, MinWidth = 40, CornerRadius = new CornerRadius(20), Background = Theme.Compose,
            Padding = new Thickness(large ? 18 : 0, 0, large ? 14 : 0, 0), Child = row,
        };
        row.HorizontalAlignment = HorizontalAlignment.Center;
        return Parts.Plain(pill, onCompose, "Compose (C)");
    }

    /// Your drafts (Gmail's, so they're the same everywhere): click to carry on writing.
    FrameworkElement DraftsSection()
    {
        var rows = new StackPanel();
        for (var i = 0; i < store.ShownDrafts.Count; i++)
        {
            var item = store.ShownDrafts[i];
            var grid = new Grid { ColumnSpacing = 10, Padding = new Thickness(16, 10, 16, 10), Background = Theme.Transparent };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(30) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var icon = Theme.Icon(Glyphs.Document, 15, Theme.Secondary);
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            grid.Children.Add(icon);
            var lines = new StackPanel { Spacing = 2 };
            var top = new Grid();
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            top.Children.Add(Theme.Label(item.To.Length == 0 ? "No recipient yet" : "To " + MailStore.Names(item.To), 13, FontWeights.Medium));
            var when = Theme.Label(Format.ListTime(item.Date), 11.5, color: Theme.Secondary);
            Grid.SetColumn(when, 1);
            top.Children.Add(when);
            lines.Children.Add(top);
            var text = new TextBlock { FontFamily = Theme.Text, FontSize = Theme.Size(13), TextTrimming = TextTrimming.CharacterEllipsis, MaxLines = 1 };
            text.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = item.Subject.Length == 0 ? "(No subject)" : item.Subject, Foreground = Theme.Primary });
            text.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = "  " + item.Snippet, Foreground = Theme.Secondary });
            lines.Children.Add(text);
            Grid.SetColumn(lines, 1);
            grid.Children.Add(lines);
            grid.PointerEntered += (_, _) => grid.Background = Theme.Hover;
            grid.PointerExited += (_, _) => grid.Background = Theme.Transparent;
            grid.Tapped += (_, _) => _ = store.OpenDraftAsync(item);
            var menu = new MenuFlyout();
            var delete = new MenuFlyoutItem { Text = "Delete Draft", Icon = new FontIcon { Glyph = Glyphs.Delete } };
            delete.Click += (_, _) => store.DeleteGmailDraft(item.Id);
            menu.Items.Add(delete);
            grid.ContextFlyout = menu;
            rows.Children.Add(grid);
            if (i < store.ShownDrafts.Count - 1) rows.Children.Add(new Rectangle { Height = 1, Fill = Theme.Divider, Margin = new Thickness(56, 0, 0, 0) });
        }
        return Card("Drafts", null, rows);
    }

    /// Emails waiting to go (top of Drafts): who to, the subject, when; Send Now or Cancel.
    FrameworkElement ScheduledSection()
    {
        var rows = new StackPanel();
        for (var i = 0; i < store.ShownScheduled.Count; i++)
        {
            var item = store.ShownScheduled[i];
            var grid = new Grid { ColumnSpacing = 10, Padding = new Thickness(16, 10, 16, 10) };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(30) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var icon = Theme.Icon("", 15, Theme.Blue);
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            grid.Children.Add(icon);
            var lines = new StackPanel { Spacing = 2 };
            lines.Children.Add(Theme.Label("To " + MailStore.Names(item.To), 13, FontWeights.SemiBold));
            lines.Children.Add(Theme.Label(item.Subject.Length == 0 ? "(No subject)" : item.Subject, 12.5, color: Theme.Secondary));
            Grid.SetColumn(lines, 1);
            grid.Children.Add(lines);
            var when = Theme.Label(item.SendAt.LocalDateTime.ToString("ddd d MMM") + ", " + Format.Time(item.SendAt), 11.5, FontWeights.Medium, Theme.Blue);
            Grid.SetColumn(when, 2);
            grid.Children.Add(when);
            var more = Parts.IconButton(Glyphs.More, "Send now, or cancel", () => { }, 24, 12);
            more.Flyout = ConversationView.ScheduledMenu(store, item);
            Grid.SetColumn(more, 3);
            grid.Children.Add(more);
            rows.Children.Add(grid);
            if (i < store.ShownScheduled.Count - 1) rows.Children.Add(new Rectangle { Height = 1, Fill = Theme.Divider, Margin = new Thickness(56, 0, 0, 0) });
        }
        return Card("Scheduled", Glyphs.Clock, rows);
    }

    /// A section's heading and its white card.
    static FrameworkElement Card(string title, string? glyph, FrameworkElement rows)
    {
        var stack = new StackPanel { Spacing = 5 };
        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, Padding = new Thickness(4, 0, 0, 0) };
        if (glyph != null) header.Children.Add(Theme.Icon(glyph, 10.5, Theme.Blue));
        header.Children.Add(Theme.Label(title, 11.5, FontWeights.Medium, Theme.Secondary));
        stack.Children.Add(header);
        stack.Children.Add(new Border
        {
            Background = Theme.Card, CornerRadius = new CornerRadius(12), Child = rows, BorderBrush = Theme.CardEdge, BorderThickness = new Thickness(1),
        });
        return stack;
    }

    /// While searching: only unread, only with attachments, only received or only sent.
    FrameworkElement SearchFilters()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Padding = new Thickness(4, 0, 4, 0) };
        row.Children.Add(Chip("Unread", Glyphs.Unread, store.UnreadOnly, () => store.UnreadOnly = !store.UnreadOnly));
        row.Children.Add(Chip("Attachments", Glyphs.Attach, store.AttachmentsOnly, () => store.AttachmentsOnly = !store.AttachmentsOnly));
        row.Children.Add(Chip("Received", "", store.Directions == MailStore.Direction.Received,
            () => store.Directions = store.Directions == MailStore.Direction.Received ? MailStore.Direction.All : MailStore.Direction.Received));
        row.Children.Add(Chip("Sent", "", store.Directions == MailStore.Direction.Sent,
            () => store.Directions = store.Directions == MailStore.Direction.Sent ? MailStore.Direction.All : MailStore.Direction.Sent));
        if (store.IsFiltering)
        {
            var clear = Parts.Plain(Theme.Label("Clear", 12, color: Theme.Blue), store.ClearFilters);
            clear.VerticalAlignment = VerticalAlignment.Center;
            clear.Margin = new Thickness(4, 0, 0, 0);
            row.Children.Add(clear);
        }
        return new ScrollViewer
        {
            Content = row, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollMode = ScrollMode.Enabled,
            VerticalScrollMode = ScrollMode.Disabled,
        };

        static FrameworkElement Chip(string title, string glyph, bool on, Action action)
        {
            var color = on ? Theme.Blue : Theme.PrimaryFaded(0.75);
            var inner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            inner.Children.Add(Theme.Icon(glyph, 11.5, color));
            inner.Children.Add(Theme.Label(title, 12, FontWeights.Medium, color));
            var pill = new Border
            {
                Height = 26, Padding = new Thickness(10, 0, 10, 0), CornerRadius = new CornerRadius(13), Child = inner,
                Background = on ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.12)) : Theme.Card,
                BorderBrush = on ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.4)) : Theme.CardBorder,
                BorderThickness = new Thickness(1),
            };
            return Parts.Plain(pill, action);
        }
    }

    /// Newton's tabs.
    FrameworkElement MailboxTabs()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        var tabs = MailboxInfo.Tabs.ToList();
        if (!tabs.Contains(store.Mailbox)) tabs.Add(store.Mailbox);   // Spam or the Bin, while you're in it
        foreach (var box in tabs)
        {
            var selected = store.Mailbox == box && store.SearchResults == null;
            var count = box == Mailbox.Inbox ? store.UnreadCount : 0;
            var inner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            var (outline, filled) = box.Glyph();
            inner.Children.Add(Theme.Icon(selected ? filled : outline, 12.5));
            inner.Children.Add(Theme.Label(box.Title(), 13, selected ? FontWeights.Medium : FontWeights.Normal));
            if (count > 0) inner.Children.Add(Theme.Label(count.ToString(), 13, color: Theme.Secondary));
            var pill = new Border
            {
                Height = 28, Padding = new Thickness(11, 0, 11, 0), CornerRadius = new CornerRadius(14),
                Background = selected ? Theme.SelectedTab : Theme.Transparent, Child = inner,
            };
            if (!selected) Parts.Hoverable(pill, Theme.Transparent, Theme.Hover);
            row.Children.Add(Parts.Plain(pill, () => store.Show(box)));
        }
        return row;
    }

    static FrameworkElement Empty(string glyph, string title, string? description)
    {
        var stack = new StackPanel { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 40, 0, 0) };
        var icon = Theme.Icon(glyph, 34, Theme.Secondary);
        icon.HorizontalAlignment = HorizontalAlignment.Center;
        stack.Children.Add(icon);
        var heading = Theme.Label(title, 17, FontWeights.SemiBold);
        heading.HorizontalAlignment = HorizontalAlignment.Center;
        stack.Children.Add(heading);
        if (description != null)
        {
            var text = Theme.Label(description, 12.5, color: Theme.Secondary);
            text.HorizontalAlignment = HorizontalAlignment.Center;
            text.TextWrapping = TextWrapping.Wrap;
            text.TextAlignment = TextAlignment.Center;
            text.MaxWidth = 360;
            stack.Children.Add(text);
        }
        return stack;
    }

    FrameworkElement ErrorBar(string error)
    {
        var bar = new InfoBar
        {
            Severity = InfoBarSeverity.Warning, IsOpen = true, Message = error, IsClosable = true,
        };
        bar.Closed += (_, _) => { store.Error = null; store.Notify(); };
        return bar;
    }
}
