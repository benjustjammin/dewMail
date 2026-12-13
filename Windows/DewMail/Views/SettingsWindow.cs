using DewMail.Model;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Graphics;
using Windows.Storage.Pickers;

namespace DewMail.Views;

/// Settings (the Mac's SettingsView): a sidebar of pages, each a column of grouped cards with a short note under each,
/// in the app's own look. Changes take effect at once.
public sealed partial class SettingsWindow : Window
{
    static SettingsWindow? open;
    readonly MailStore store;
    readonly Action<string> applyAppearance;
    readonly Grid root;
    readonly StackPanel sidebar = new() { Spacing = 2, Padding = new Thickness(10, 8, 10, 10) };
    readonly StackPanel page = new() { Spacing = 6, Padding = new Thickness(28, 6, 28, 28), MaxWidth = 620 };
    readonly ScrollViewer pageScroll = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    string current = Settings.Get("settingsPage", "account");

    static readonly (string Id, string Title, string Glyph)[] Pages =
    [
        ("account", "Account", ""), ("inbox", "Inbox", ""), ("writing", "Writing", ""),
        ("notifications", "Notifications", ""), ("appearance", "Appearance", ""), ("privacy", "Privacy", ""),
        ("downloads", "Downloads", ""), ("shortcuts", "Shortcuts", ""),
    ];

    /// Opens Settings (or brings it forward), optionally at a page.
    public static void Show(MailStore store, ElementTheme theme, Action<string> applyAppearance, string? at = null)
    {
        if (open == null)
        {
            open = new SettingsWindow(store, theme, applyAppearance);
            open.Closed += (_, _) => open = null;
        }
        if (at != null) open.Go(at);
        open.Activate();
    }

    SettingsWindow(MailStore store, ElementTheme theme, Action<string> applyAppearance)
    {
        this.store = store;
        this.applyAppearance = applyAppearance;
        Title = "Settings";
        root = new Grid { RequestedTheme = theme, Background = Theme.Background };
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(200) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(40) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var titleBar = new Grid { Background = Theme.Transparent };
        Grid.SetColumnSpan(titleBar, 2);
        var heading = Theme.Label("Settings", 12, color: Theme.Secondary);
        heading.Margin = new Thickness(16, 0, 0, 0);
        titleBar.Children.Add(heading);
        root.Children.Add(titleBar);
        Grid.SetRow(sidebar, 1);
        root.Children.Add(sidebar);
        pageScroll.Content = page;
        Grid.SetRow(pageScroll, 1);
        Grid.SetColumn(pageScroll, 1);
        root.Children.Add(pageScroll);
        Content = root;

        ExtendsContentIntoTitleBar = true;
        SetTitleBar(titleBar);
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonForegroundColor = Theme.Primary.Color;
        AppWindow.SetIcon(System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "DewMail.ico"));
        var scale = (App.WindowHandle != IntPtr.Zero ? GetDpiForWindow(App.WindowHandle) : 96) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(780 * scale), (int)(620 * scale)));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.IsMinimizable = false;
            presenter.PreferredMinimumWidth = (int)(640 * scale);
            presenter.PreferredMinimumHeight = (int)(420 * scale);
        }
        root.KeyDown += (_, e) => { if (e.Key == Windows.System.VirtualKey.Escape) Close(); };
        store.Changed += Refresh;
        Closed += (_, _) => store.Changed -= Refresh;
        Go(current);
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr hwnd);

    void Refresh()
    {
        // Things that change underneath (signing in, Gmail's addresses arriving) show without reopening; not while
        // you're typing in a field on the page.
        if (Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(root.XamlRoot) is TextBox or PasswordBox) return;
        Go(current);
    }

    void Go(string id)
    {
        current = id;
        Settings.Set("settingsPage", id);
        Theme.IsDark = root.ActualTheme == ElementTheme.Dark;
        BuildSidebar();
        var offset = pageScroll.VerticalOffset;
        page.Children.Clear();
        // An account's own page ("account:<key>") is under Account, with a way back.
        var accountKey = id.StartsWith("account:") ? id["account:".Length..] : null;
        if (accountKey != null) page.Children.Add(BackToAccounts());
        var title = Theme.Label(accountKey != null ? AccountPageTitle(accountKey) : Pages.First(p => p.Id == id).Title, 22, FontWeights.Bold, display: true);
        title.Margin = new Thickness(4, 0, 0, 8);
        page.Children.Add(title);
        if (accountKey != null) { AccountDetailPage(accountKey); pageScroll.ChangeView(null, offset, null, true); return; }
        switch (id)
        {
            case "account": AccountPage(); UpdatesGroup(); break;
            case "inbox": InboxPage(); break;
            case "writing": WritingPage(); break;
            case "notifications": NotificationsPage(); break;
            case "appearance": AppearancePage(); break;
            case "privacy": PrivacyPage(); break;
            case "downloads": DownloadsPage(); break;
            case "shortcuts": ShortcutsPage(); break;
        }
        pageScroll.ChangeView(null, offset, null, true);
    }

    void BuildSidebar()
    {
        sidebar.Children.Clear();
        foreach (var (id, title, glyph) in Pages)
        {
            var on = id == current || (id == "account" && current.StartsWith("account:"));
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(Theme.Icon(glyph, 14, on ? Theme.Primary : Theme.Secondary));
            row.Children.Add(Theme.Label(title, 13, on ? FontWeights.Medium : FontWeights.Normal));
            var pill = new Border
            {
                Height = 32, Padding = new Thickness(10, 0, 10, 0), CornerRadius = new CornerRadius(8), Child = row,
                Background = on ? Theme.SelectedTab : Theme.Transparent,
            };
            if (!on) Parts.Hoverable(pill, Theme.Transparent, Theme.Hover);
            sidebar.Children.Add(Parts.Plain(pill, () => Go(id)));
        }
    }

    // The pieces of a page: a heading, a white card of rows divided by hairlines, and a note underneath.

    void Group(string? heading, string? note, params FrameworkElement[] rows)
    {
        if (heading != null)
        {
            var label = Theme.Label(heading, 11.5, FontWeights.Medium, Theme.Secondary);
            label.Margin = new Thickness(6, 12, 0, 2);
            page.Children.Add(label);
        }
        var stack = new StackPanel();
        for (var i = 0; i < rows.Length; i++)
        {
            stack.Children.Add(rows[i]);
            if (i < rows.Length - 1) stack.Children.Add(new Rectangle { Height = 1, Fill = Theme.Divider, Margin = new Thickness(14, 0, 0, 0) });
        }
        page.Children.Add(new Border
        {
            Background = Theme.Card, CornerRadius = new CornerRadius(10), Child = stack,
            BorderBrush = Theme.CardEdge, BorderThickness = new Thickness(1),
        });
        if (note != null)
        {
            var text = Theme.Label(note, 11.5, color: Theme.Secondary);
            text.TextWrapping = TextWrapping.Wrap;
            text.Margin = new Thickness(6, 2, 6, 0);
            page.Children.Add(text);
        }
    }

    static Grid Row(string label, FrameworkElement? control, string? detail = null)
    {
        var grid = new Grid { Padding = new Thickness(14, 8, 12, 8), MinHeight = 44, ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 1 };
        var text = Theme.Label(label, 13);
        text.TextWrapping = TextWrapping.Wrap;
        words.Children.Add(text);
        if (detail != null)
        {
            var sub = Theme.Label(detail, 11.5, color: Theme.Secondary);
            sub.TextWrapping = TextWrapping.Wrap;
            words.Children.Add(sub);
        }
        grid.Children.Add(words);
        if (control != null)
        {
            control.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(control, 1);
            grid.Children.Add(control);
        }
        return grid;
    }

    static Grid Toggle(string label, bool on, Action<bool> set, string? detail = null)
    {
        var toggle = new ToggleSwitch { IsOn = on, OnContent = "", OffContent = "", MinWidth = 0, Margin = new Thickness(0, 0, -12, 0) };
        toggle.Toggled += (_, _) => set(toggle.IsOn);
        return Row(label, toggle, detail);
    }

    static Grid Choice<T>(string label, IEnumerable<(T Value, string Title)> options, T selected, Action<T> set)
    {
        var list = options.ToList();
        var box = new ComboBox { MinWidth = 180 };
        foreach (var (_, title) in list) box.Items.Add(title);
        box.SelectedIndex = Math.Max(0, list.FindIndex(o => EqualityComparer<T>.Default.Equals(o.Value, selected)));
        box.SelectionChanged += (_, _) => { if (box.SelectedIndex >= 0) set(list[box.SelectedIndex].Value); };
        return Row(label, box);
    }

    static Button Action(string title, System.Action run, bool destructive = false)
    {
        var button = new Button { Content = title, MinWidth = 0 };
        if (destructive) button.Foreground = Theme.Red;
        button.Click += (_, _) => run();
        return button;
    }

    // Account

    void AccountPage()
    {
        AccountsGroup();

        var tracker = store.Tracker;
        var host = new TextBox { Text = tracker.Host, PlaceholderText = Tracker.DefaultHost, MinWidth = 260 };
        host.LostFocus += (_, _) => tracker.Host = host.Text.Length > 0 ? host.Text : Tracker.DefaultHost;
        var key = new PasswordBox { Password = tracker.Key, PlaceholderText = "Paste the key", MinWidth = 260 };
        key.LostFocus += (_, _) => { tracker.Key = key.Password; _ = store.CheckTrackingAsync(); };
        var result = Theme.Label("", 12, color: Theme.Secondary);
        var check = Action("Check", () => _ = Check());
        var checkRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        checkRow.Children.Add(result);
        checkRow.Children.Add(check);
        Group("Read tracking", "The server that records opens and clicks: the key is DEWMAIL_KEY in its .env (on the Mac it's in Settings → Account). " +
              "The server keeps the shared record of tracked emails, so ones tracked from the Mac, iPhone or Windows show everywhere.",
            Row("Server", host), Row("Key", key), Row("", checkRow));

        async Task Check()
        {
            tracker.Host = host.Text.Length > 0 ? host.Text : Tracker.DefaultHost;
            tracker.Key = key.Password;
            result.Text = "Checking…";
            var problem = await tracker.ProblemAsync();
            result.Text = problem ?? "✓ Connected";
            result.Foreground = problem == null ? Theme.Green : Theme.Orange;
            if (problem == null) _ = store.CheckTrackingAsync();
        }
    }

    /// Updates, as the Mac's Check for Updates: the version, and a newer one downloaded and ready.
    void UpdatesGroup()
    {
        var result = Theme.Label("", 12, color: Theme.Secondary);
        result.TextWrapping = TextWrapping.Wrap;
        var bar = new ProgressBar { Width = 140, Minimum = 0, Maximum = 100, VerticalAlignment = VerticalAlignment.Center };
        Button check = null!, restart = null!;
        check = Action("Check for Updates", () => _ = Check());
        restart = Action("Restart to Update", () => _ = Updates.RestartNowAsync());
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        buttons.Children.Add(result);
        buttons.Children.Add(bar);
        buttons.Children.Add(check);
        buttons.Children.Add(restart);
        Group("Updates", Updates.CanUpdate
                ? "Dew Mail looks for a new version each time it opens (and daily while it's open), and downloads it. Restart to use it then, or it's in place the next time you open Dew Mail."
                : "This copy was built or installed by hand, so it doesn't update itself. Install Dew Mail with its Setup to get updates.",
            Row("Version", Theme.Label(Updates.Version, 13, color: Theme.Secondary)), Row("", buttons));

        Show();
        Updates.Changed += Show;
        result.Unloaded += (_, _) => Updates.Changed -= Show;

        // Downloading (with how far it's got), ready (Restart), or neither (Check, and what the last check found).
        void Show()
        {
            var downloading = Updates.DownloadingVersion;
            var ready = Updates.ReadyVersion;
            bar.Visibility = downloading != null ? Visibility.Visible : Visibility.Collapsed;
            bar.Value = Updates.Progress;
            check.Visibility = downloading == null && ready == null ? Visibility.Visible : Visibility.Collapsed;
            restart.Visibility = ready != null ? Visibility.Visible : Visibility.Collapsed;
            if (downloading != null) result.Text = $"Downloading version {downloading}… {Updates.Progress}%";
            else if (ready != null) result.Text = $"Version {ready} is ready.";
        }

        async Task Check()
        {
            result.Text = "Checking…";
            var said = await Updates.CheckAsync();
            Show();
            if (Updates.ReadyVersion == null) result.Text = said;
        }
    }

    async Task SignInAsync()
    {
        await store.SignInAsync();
        Go(current);
    }

    // Inbox

    void InboxPage()
    {
        Group("The list", "With sent emails in the inbox, a conversation where you sent the last email stays in view, with its read status, until you archive it or they reply.",
            Toggle("Starred at the top", store.StarredOnTop, v => store.StarredOnTop = v),
            Toggle("Sent emails in the inbox", store.SentInInbox, v => { store.SentInInbox = v; _ = store.RefreshAsync(); }),
            Toggle("Draft and scheduled markers", store.ShowDraftsInList, v => store.ShowDraftsInList = v));
        Group("Conversations", "Off: archiving or deleting the open email closes it and goes back to the inbox. On: the next one opens in its place.",
            Choice("Order", [(false, "Oldest first"), (true, "Newest first")], store.NewestFirst, v => store.NewestFirst = v),
            Toggle("Mark as read when archiving", store.MarkReadOnArchive, v => store.MarkReadOnArchive = v),
            Toggle("Open the next email after archiving or deleting", store.OpensNextAfterAction, v => store.OpensNextAfterAction = v));
        SendersGroup();
    }

    bool watchingSenders;

    /// Blocked and muted senders (shared through Dew's server, so the same on every device), each with its undo.
    void SendersGroup()
    {
        if (!watchingSenders)
        {
            // Changed here, or arriving from another device: the page shows it.
            watchingSenders = true;
            void Changed() { if (current == "inbox") Go(current); }
            store.Senders.Changed += Changed;
            Closed += (_, _) => store.Senders.Changed -= Changed;
        }
        const string about = "Blocked: their emails go straight to the Bin. Muted: their emails still arrive, without a notification, and don't count on the badge. The same on all your devices (kept on your Dew server, so it works with any email provider).";
        var list = store.Senders.List;
        if (list.Count == 0)
        {
            var none = Row("No one. Mute or block a sender from an email's reply menu, or by right-clicking a conversation.", null);
            Group("Blocked and muted", about, none);
            return;
        }
        Group("Blocked and muted", about, list.Select(entry =>
        {
            var blocked = entry.Rule == SenderRules.Block;
            return (FrameworkElement)Row(entry.Address,
                Action(blocked ? "Unblock" : "Unmute", () => store.Senders.Set(null, entry.Address)),
                blocked ? "Blocked" : "Muted");
        }).ToArray());
    }

    // Writing, with signatures

    void WritingPage()
    {
        Group("Sending", "Track starts on for each new email (you can turn it off as you write). Undo: Gmail isn't told about a send, archive or delete until the time's up.",
            Toggle("Track new emails", store.TrackByDefault, v => store.TrackByDefault = v),
            Choice("Undo send, archive and delete", new[] { 0, 5, 10, 20, 30 }.Select(s => (s, s == 0 ? "Off" : $"{s} seconds")), store.UndoSeconds,
                v => store.UndoSeconds = v));

        var note = Theme.Label("Signatures are with each account now: Settings › Account, then the account.", 11.5, color: Theme.Secondary);
        note.TextWrapping = TextWrapping.Wrap;
        note.Margin = new Thickness(6, 4, 6, 0);
        page.Children.Add(Parts.Plain(note, () => Go("account")));
    }

    /// An account's signatures (its page): its own ones, which is its default, editing them, and new ones.
    void SignaturesGroup(string key, string? accountEmail, bool canImport)
    {
        var book = store.Signatures;
        var mine = store.AccountSignatures(key);
        var defaultID = store.AccountDefaultSignature(key);
        var rows = new List<FrameworkElement>();
        if (mine.Count == 0) rows.Add(Row("No signatures yet.", null));
        foreach (var signature in mine)
        {
            var isDefault = defaultID == signature.Id;
            var row = new Grid { Padding = new Thickness(10, 8, 12, 8), ColumnSpacing = 10, MinHeight = 48 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var tick = Parts.Plain(Theme.Icon(isDefault ? "" : "", 15, isDefault ? Theme.Blue : Theme.Secondary),
                () => { store.MakeDefaultSignature(isDefault ? null : signature.Id, key); Go(current); }, isDefault ? "The default" : "Make the default");
            tick.Width = 28;
            tick.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(tick);
            var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 1 };
            words.Children.Add(Theme.Label(signature.Name, 13));
            words.Children.Add(Theme.Label(signature.FromGmail ? "From Gmail" + (signature.Email != null ? " · " + signature.Email : "")
                : signature.Text == null ? "HTML" : "Text", 11.5, color: Theme.Secondary));
            Grid.SetColumn(words, 1);
            row.Children.Add(words);
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            buttons.Children.Add(Action("Edit", () => _ = EditSignatureAsync(signature)));
            buttons.Children.Add(Parts.IconButton(Glyphs.Delete, "Delete", () => { book.Delete(signature.Id); Go(current); }, 30, 13));
            Grid.SetColumn(buttons, 2);
            row.Children.Add(buttons);
            rows.Add(row);
        }
        Group("Signatures", "The ticked one goes on new emails from this account (an address's own Gmail signature on emails from it). " +
              "Pick another of its signatures as you write. On the Mac, signatures sync through iCloud; on Windows they're kept on this PC.", rows.ToArray());

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(2, 6, 0, 0) };
        var add = new DropDownButton { Content = "New Signature" };
        var menu = new MenuFlyout();
        var text = new MenuFlyoutItem { Text = "Text" };
        text.Click += (_, _) => _ = EditSignatureAsync(new Signature { Name = $"Signature {mine.Count + 1}", Text = "", Html = "", Email = accountEmail }, isNew: true);
        var html = new MenuFlyoutItem { Text = "HTML" };
        html.Click += (_, _) => _ = EditSignatureAsync(new Signature { Name = $"Signature {mine.Count + 1}", Html = StarterHtml, Email = accountEmail }, isNew: true);
        menu.Items.Add(text);
        menu.Items.Add(html);
        add.Flyout = menu;
        actions.Children.Add(add);
        if (store.IsSignedIn && canImport) actions.Children.Add(Action("Import from Gmail", () => _ = ImportAsync()));
        page.Children.Add(actions);

        async Task ImportAsync()
        {
            await store.ImportGmailSignaturesAsync();
            Go(current);
        }
    }

    const string StarterHtml = """
        <div style="font-family:'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;color:#333">
          <b>Your Name</b><br>
          <span style="color:#777">Job title · Company</span><br>
          <a href="https://example.com" style="color:#2a6fe8;text-decoration:none">example.com</a>
        </div>
        """;

    /// The signature editor: a name, and plain text (most people) or HTML with a preview (designed ones, like Gmail's).
    async Task EditSignatureAsync(Signature signature, bool isNew = false)
    {
        var name = new TextBox { Header = "Name", Text = signature.Name };
        var stack = new StackPanel { Spacing = 10, Width = 480 };
        stack.Children.Add(name);
        TextBox body;
        HtmlMessage? preview = null;
        if (signature.Text != null)
        {
            body = new TextBox
            {
                Header = "Signature", Text = signature.Text, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 160,
                PlaceholderText = "Your name\nJob title · Company\n0123 456 789",
            };
            ScrollViewer.SetVerticalScrollBarVisibility(body, ScrollBarVisibility.Auto);
            stack.Children.Add(body);
        }
        else
        {
            stack.Children.Add(Theme.Label("Preview", 11.5, color: Theme.Secondary));
            preview = new HtmlMessage(_ => { });
            preview.View.MaxHeight = 160;
            preview.Load(signature.Html, true, false, Theme.IsDark, false);
            stack.Children.Add(new Border
            {
                Background = Theme.Card, CornerRadius = new CornerRadius(8), Padding = new Thickness(10), MinHeight = 60, Child = preview.View,
                BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1),
            });
            body = new TextBox
            {
                Header = "HTML", Text = signature.Html, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 170,
                FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 12, IsSpellCheckEnabled = false,
            };
            ScrollViewer.SetVerticalScrollBarVisibility(body, ScrollBarVisibility.Auto);
            body.TextChanged += (_, _) => preview.Load(body.Text, true, false, Theme.IsDark, false);
            stack.Children.Add(body);
        }
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.ActualTheme, Title = isNew ? "New Signature" : "Edit Signature",
            Content = new ScrollViewer { Content = stack, MaxHeight = 520 }, PrimaryButtonText = "Save", CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        name.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = name.Text.Trim().Length > 0;
        var saved = await dialog.ShowAsync() == ContentDialogResult.Primary;
        preview?.Close();
        if (!saved) return;
        signature.Name = name.Text.Trim();
        if (signature.Text != null)
        {
            signature.Text = body.Text.Replace("\r\n", "\n").Replace('\r', '\n');
            signature.Html = Signature.HtmlFrom(signature.Text);
        }
        else signature.Html = body.Text;
        store.Signatures.Save(signature);
        Go(current);
    }

    // Notifications

    void NotificationsPage()
    {
        Group("Notifications", "Opens and clicks: the first open and first click of each tracked email (on the Mac this is chosen per email as you send).",
            Toggle("New emails", store.NotifyNewMail, v => store.NotifyNewMail = v),
            Toggle("Opens and clicks on tracked emails", store.Tracker.Notify, v => store.Tracker.Notify = v));
        var chosen = Notifications.ChosenButtons;
        Group("Buttons on new-mail notifications", "Reply has a box to write in, right in the notification; it's sent with your signature, as a reply from the app is.",
            Notifications.Buttons.Select(b => (FrameworkElement)Toggle(b.Title, chosen.Contains(b.Id), on =>
            {
                var list = Notifications.ChosenButtons;
                list.Remove(b.Id);
                if (on) list.Add(b.Id);
                Notifications.ChosenButtons = Notifications.Buttons.Select(x => x.Id).Where(list.Contains).ToList();
            })).ToArray());
        Group("Taskbar", "New emails only counts unread ones that arrived since you last had Dew Mail in front.",
            Choice("Number on the taskbar icon", [("all", "All unread in the inbox"), ("new", "New emails only"), ("none", "None")],
                !store.ShowBadge ? "none" : store.BadgeNewOnly ? "new" : "all",
                v => { store.ShowBadge = v != "none"; store.BadgeNewOnly = v == "new"; }));
    }

    // Appearance, privacy, downloads, shortcuts

    void AppearancePage()
    {
        Group(null, "Automatic follows Windows (Settings → Personalisation → Colours). Emails are turned dark too, with Original colours on each one that has its own. Text size covers everything, emails included; in a big window it grows a little more, as on the Mac.",
            Choice("Appearance", [("system", "Automatic"), ("light", "Light"), ("dark", "Dark")], Settings.Get("appearance", "system"), v =>
            {
                applyAppearance(v);
                root.RequestedTheme = v switch { "light" => ElementTheme.Light, "dark" => ElementTheme.Dark, _ => ElementTheme.Default };
                root.Background = null;
                DispatcherQueue.TryEnqueue(() => { Theme.IsDark = root.ActualTheme == ElementTheme.Dark; root.Background = Theme.Background; Go(current); });
            }),
            Choice("Text size", TextScale.Choices.Select(c => (c.Id, c.Title)), TextScale.Choice, v => { TextScale.Choice = v; Go(current); }));
    }

    void PrivacyPage()
    {
        Group(null, "Off: pictures wait until you choose Load images on an email. Either way, nothing in an email can run code.",
            Toggle("Load images in emails", store.LoadImages, v => store.LoadImages = v));
        Group(null, "Takes out the invisible images senders (newsletters, sales tools, other read-receipt apps) use to see when and where you opened their email. Ordinary pictures stay.",
            Toggle("Block email trackers", store.BlockTrackers, v => store.BlockTrackers = v));
    }

    void DownloadsPage()
    {
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        buttons.Children.Add(Action("Choose Folder…", () => _ = ChooseAsync()));
        if (Model.Downloads.Chosen != null) buttons.Children.Add(Action("Use Downloads", () => { Model.Downloads.Chosen = null; Go(current); }));
        Group(null, "Where the download arrow on an attachment saves it. Right-click an attachment for Save As… to put one somewhere else.",
            Row("Save attachments to", Theme.Label(Model.Downloads.Folder, 12, color: Theme.Secondary)), Row("", buttons));

        async Task ChooseAsync()
        {
            var picker = new FolderPicker { SuggestedStartLocation = PickerLocationId.Downloads };
            picker.FileTypeFilter.Add("*");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            if (await picker.PickSingleFolderAsync() is { } folder) { Model.Downloads.Chosen = folder.Path; Go(current); }
        }
    }

    void ShortcutsPage()
    {
        Group(null, "The little keys on Reply, Archive, Compose and the rest. They're all listed under the keyboard button too (Ctrl+/).",
            Toggle("Show shortcut keys on buttons", store.ShowKeyHints, v => store.ShowKeyHints = v));
        foreach (var (title, items) in Shortcuts.Groups)
            Group(title, null, items.Select(i => (FrameworkElement)Row(i.What, Theme.Label(i.Keys, 12.5, color: Theme.Secondary))).ToArray());
    }
}

/// Dew Mail's keyboard shortcuts, for the list under the keyboard button and in Settings.
public static class Shortcuts
{
    public static readonly (string Title, (string What, string Keys)[] Items)[] Groups =
    [
        ("Reading", [("Next / previous email", "J  K"), ("Close the conversation", "Esc"), ("Search", "Ctrl+K  /"), ("Refresh", "F5")]),
        ("On the email under the pointer, or the open one",
            [("Reply", "R"), ("Reply All", "A"), ("Forward", "F"), ("Archive / Move to Inbox", "E"), ("Star / unstar", "S"),
             ("Mark as read / unread", "U"), ("Delete (to Gmail's Bin)", "Del"), ("Undo", "Ctrl+Z")]),
        ("Writing", [("New email", "C  Ctrl+N"), ("Send", "Ctrl+↵"), ("Send later", "Ctrl+Shift+↵"), ("Bold, italic, underline", "Ctrl+B  Ctrl+I  Ctrl+U"),
            ("Bulleted list", "Ctrl+Shift+8"), ("Numbered list", "Ctrl+Shift+7"), ("Add link", "Ctrl+K"), ("Clear formatting", "Ctrl+\\"),
            ("Close (keeps the draft)", "Esc")]),
        ("Windows", [("Settings", "Ctrl+,"), ("Keyboard shortcuts", "Ctrl+/")]),
    ];
}
