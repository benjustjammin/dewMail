using DewMail.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.System;

namespace DewMail.Views;

/// Writing, in the inbox's look (the Mac's ComposeView). In its own window (new emails, forwards, or a reply popped
/// out) or at the bottom of the conversation you're replying to. From (your addresses), To, Cc, Bcc and Subject; the
/// words with formatting and spelling; your signature; attachments; then Track (the drop), Notify and Send (with Send
/// Later on its arrow). The draft lives in the store, so popping a reply out keeps every word.
public sealed class ComposeView
{
    readonly MailStore store;
    readonly bool inline;
    /// Closes its window (in a window) — the store has already dealt with the draft.
    readonly Action? closeWindow;
    public Draft? Shown { get; private set; }

    public FrameworkElement Root => root;
    readonly Grid root = new();
    readonly RichEditor editor;
    readonly StackPanel fields = new();
    readonly Border fieldsPanel = new();
    readonly StackPanel formatBar = new() { Orientation = Orientation.Horizontal, Spacing = 2 };
    readonly StackPanel attachments = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    readonly Grid signatureRow = new();
    readonly Border signaturePreview = new() { Height = 92, Opacity = 0.8, IsHitTestVisible = false };
    readonly TextBlock problem = new() { FontSize = Theme.Size(12), TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
    readonly Border laterPanel = new() { Visibility = Visibility.Collapsed };
    readonly Grid bottomBar = new();
    readonly TextBlock headerText = new();
    AutoSuggestBox? to, cc, bcc;
    TextBox? subject;
    bool showingCopies, sending, loading;
    DateTimeOffset picked = DateTimeOffset.Now;
    RichEditor.FormatState format = new(false, false, false, null);
    HtmlMessage? signatureView;

    public ComposeView(MailStore store, bool inline, Action? closeWindow = null)
    {
        this.store = store;
        this.inline = inline;
        this.closeWindow = closeWindow;
        editor = new RichEditor(Theme.IsDark, Hex(inline ? Panel : Theme.BackgroundColor));
        editor.View.DefaultBackgroundColor = inline ? Panel : Theme.BackgroundColor;   // no white flash before it loads
        editor.Changed += () =>
        {
            if (Shown == null || loading) return;
            var content = editor.Current;
            (Shown.BodyHtml, Shown.Text, Shown.Links) = (content.Html, content.Text, content.Links);
            store.DraftEdited();
            UpdateSend();
        };
        editor.StateChanged += state => { format = state; BuildFormatBar(); };
        editor.SendRequested += () => _ = SendAsync();
        editor.LaterRequested += ToggleLater;
        editor.EscapeRequested += () => _ = CloseAsync();
        editor.LinkRequested += url => _ = AskLinkAsync(url);
        // A picture pasted or added: kept with the draft, to go out inside the email.
        editor.PictureAdded += picture => { if (Shown != null) Shown.Pictures[picture.Id] = picture; };
        editor.Problem += text => ShowProblem(text);
        Build();
    }

    /// The inline reply's soft panels: the page's warm background at 60% over the white card, as one solid colour, so
    /// the words' editor (a web page, which can't be see-through) is exactly the same shade as the panel around it.
    static Windows.UI.Color Panel
    {
        get
        {
            var (card, page) = (Theme.Card.Color, Theme.BackgroundColor);
            static byte Mix(byte a, byte b) => (byte)Math.Round(a * 0.4 + b * 0.6);
            return Windows.UI.Color.FromArgb(255, Mix(card.R, page.R), Mix(card.G, page.G), Mix(card.B, page.B));
        }
    }

    static string Hex(Windows.UI.Color c) => $"#{c.R:x2}{c.G:x2}{c.B:x2}";

    /// Shows a draft (a new one, or the one the store has now).
    public void Load(Draft draft)
    {
        Shown = draft;
        loading = true;
        showingCopies = draft.Cc.Length > 0 || draft.Bcc.Length > 0;
        BuildFields();
        editor.AddPictures(draft.Pictures.Values);   // first, so the pictures in what it says show
        editor.Set(draft.BodyHtml);
        loading = false;
        headerText.Text = inline ? "Reply to " + MailStore.Names(draft.To)
            : draft.ReplyTo != null ? "Reply" : draft.ForwardOf != null ? "Forward" : "New Email";
        BuildFormatBar();
        BuildAttachments();
        BuildSignature();
        BuildBottomBar();
        problem.Visibility = Visibility.Collapsed;
        laterPanel.Visibility = Visibility.Collapsed;
        FocusFirst(draft);
    }

    /// Where typing starts: the words for a reply (or a draft with someone to send to), else To. Once it's on screen.
    void FocusFirst(Draft draft)
    {
        if (draft.ReplyTo != null || draft.To.Length > 0) { editor.Focus(); return; }
        if (to is not { } box) return;
        if (box.IsLoaded) box.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => box.Focus(FocusState.Programmatic));
        else box.Loaded += (_, _) => box.Focus(FocusState.Programmatic);
    }

    public void Release() => editor.Close();

    // Layout

    void Build()
    {
        var stack = new Grid { RowSpacing = inline ? 8 : 10 };
        // Rows: header, fields, words (fill), problem, later, divider, bottom bar.
        foreach (var height in new[] { GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto, GridLength.Auto, GridLength.Auto, GridLength.Auto })
            stack.RowDefinitions.Add(new RowDefinition { Height = height });

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        if (inline) title.Children.Add(Theme.Icon(Glyphs.Reply, 12, Theme.Secondary));
        headerText.FontFamily = Theme.Text;
        headerText.FontSize = inline ? 12.5 : 15.5;
        headerText.FontWeight = inline ? FontWeights.Medium : FontWeights.SemiBold;
        headerText.Foreground = inline ? Theme.Secondary : Theme.Primary;
        headerText.TextTrimming = TextTrimming.CharacterEllipsis;
        headerText.VerticalAlignment = VerticalAlignment.Center;
        title.Children.Add(headerText);
        if (inline)
        {
            var copies = Parts.Plain(Theme.Label("Cc Bcc", 11.5, color: Theme.Secondary), () => { showingCopies = true; BuildFields(); },
                "Copy people in, openly (Cc) or privately (Bcc)");
            title.Children.Add(copies);
        }
        header.Children.Add(title);
        var end = inline
            ? Parts.IconButton("", "Open in its own window", () => _ = PopOutAsync(), 26, 12)
            : Parts.Plain(Theme.Label("Close", 12.5, color: Theme.Secondary), () => _ = CloseAsync(), "Close; the draft is kept in Drafts (Esc)");
        Grid.SetColumn(end, 1);
        header.Children.Add(end);
        stack.Children.Add(header);

        fieldsPanel.Child = fields;
        fieldsPanel.CornerRadius = new CornerRadius(10);
        if (inline) fieldsPanel.Background = new SolidColorBrush(Panel);
        Grid.SetRow(fieldsPanel, 1);
        stack.Children.Add(fieldsPanel);

        // The words get the room; the signature is a short preview underneath, and the header, fields and Send bar stay put.
        var words = new Grid { RowSpacing = 0 };
        words.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        words.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        words.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        words.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        formatBar.Margin = new Thickness(0, 0, 0, 4);
        words.Children.Add(formatBar);
        editor.View.MinHeight = inline ? 90 : 110;
        if (inline) editor.View.Height = 150;
        Grid.SetRow(editor.View, 1);
        words.Children.Add(editor.View);
        var below = new StackPanel { Spacing = 8 };
        below.Children.Add(new ScrollViewer
        {
            Content = attachments, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollMode = ScrollMode.Enabled,
            VerticalScrollMode = ScrollMode.Disabled,
        });
        below.Children.Add(new Rectangle { Height = 1, Fill = Theme.Divider, Opacity = 0.6, Margin = new Thickness(0, 8, 0, 0) });
        signatureRow.Margin = new Thickness(5, 0, 0, 0);
        below.Children.Add(signatureRow);
        Grid.SetRow(below, 2);
        words.Children.Add(below);
        if (!inline)
        {
            signaturePreview.Margin = new Thickness(5, 6, 0, 0);
            Grid.SetRow(signaturePreview, 3);
            words.Children.Add(signaturePreview);
        }
        var wordsBox = new Border { Child = words, Padding = new Thickness(inline ? 10 : 2, inline ? 10 : 0, inline ? 10 : 2, inline ? 10 : 0), CornerRadius = new CornerRadius(10) };
        if (inline) wordsBox.Background = new SolidColorBrush(Panel);
        Grid.SetRow(wordsBox, 2);
        stack.Children.Add(wordsBox);

        problem.Foreground = Theme.Orange;
        Grid.SetRow(problem, 3);
        stack.Children.Add(problem);
        Grid.SetRow(laterPanel, 4);
        stack.Children.Add(laterPanel);
        if (!inline)
        {
            var rule = new Rectangle { Height = 1, Fill = Theme.Divider };
            Grid.SetRow(rule, 5);
            stack.Children.Add(rule);
        }
        Grid.SetRow(bottomBar, 6);
        stack.Children.Add(bottomBar);

        root.Children.Add(stack);
        root.Padding = new Thickness(inline ? 12 : 16);
        root.Background = inline ? Theme.Card : Theme.Background;
        if (inline)
        {
            root.CornerRadius = new CornerRadius(14);
            root.BorderBrush = Theme.CardBorder;
            root.BorderThickness = new Thickness(1);
        }
        // Files dropped anywhere on it (but the words) are attached.
        root.AllowDrop = true;
        root.DragOver += (_, e) =>
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            e.AcceptedOperation = DataPackageOperation.Copy;
            e.DragUIOverride.Caption = "Attach";
        };
        root.Drop += async (_, e) =>
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            var items = await e.DataView.GetStorageItemsAsync();
            await AttachAsync(items.OfType<StorageFile>());
        };
        root.KeyDown += (_, e) =>
        {
            var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            if (e.Key == VirtualKey.Enter && ctrl) { if (shift) ToggleLater(); else _ = SendAsync(); e.Handled = true; }
            else if (e.Key == VirtualKey.Escape && !IsSuggesting()) { _ = CloseAsync(); e.Handled = true; }
        };
    }

    bool IsSuggesting() => new[] { to, cc, bcc }.Any(box => box?.IsSuggestionListOpen == true);

    // From, To, Cc, Bcc, Subject

    void BuildFields()
    {
        fields.Children.Clear();
        if (Shown is not { } draft) return;
        var rows = new List<FrameworkElement>();
        if (store.Aliases.Count > 1) rows.Add(FromRow(draft));
        if (!inline || showingCopies)
        {
            if (!inline) rows.Add(AddressRow("To", "name@example.com", draft.To, v => draft.To = v, box => to = box, copiesButton: !showingCopies));
            if (inline && showingCopies) rows.Add(AddressRow("To", "name@example.com", draft.To, v => draft.To = v, box => to = box, copiesButton: false));
            if (showingCopies)
            {
                rows.Add(AddressRow("Cc", "Copy in", draft.Cc, v => draft.Cc = v, box => cc = box, copiesButton: false));
                rows.Add(AddressRow("Bcc", "Copy in privately", draft.Bcc, v => draft.Bcc = v, box => bcc = box, copiesButton: false));
            }
            if (!inline) rows.Add(SubjectRow(draft));
        }
        for (var i = 0; i < rows.Count; i++)
        {
            fields.Children.Add(rows[i]);
            if (!inline || i < rows.Count - 1) fields.Children.Add(new Rectangle { Height = 1, Fill = Theme.Divider });
        }
        fieldsPanel.Visibility = rows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    Grid FieldRow(string label, FrameworkElement field)
    {
        var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(inline ? 12 : 2, 4, inline ? 12 : 2, 4), MinHeight = 38 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(52) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.Children.Add(Theme.Label(label, 12, color: Theme.Secondary));
        Grid.SetColumn(field, 1);
        row.Children.Add(field);
        return row;
    }

    FrameworkElement FromRow(Draft draft)
    {
        var current = store.Aliases.FirstOrDefault(a => a.Id == draft.From);
        var label = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        label.Children.Add(Theme.Label(current?.Email ?? "Choose", 13));
        label.Children.Add(Theme.Icon("", 9, Theme.Secondary));
        var button = Parts.Plain(label, () => { });
        button.HorizontalAlignment = HorizontalAlignment.Left;
        var menu = new MenuFlyout();
        foreach (var alias in store.Aliases)
        {
            var item = new MenuFlyoutItem { Text = alias.Name.Length == 0 ? alias.Email : $"{alias.Name} <{alias.Email}>" };
            // With several accounts, each address marked with its account's colour.
            if (store.HasSeveralAccounts)
                item.Icon = new FontIcon { Glyph = "", FontSize = 10,
                    Foreground = new SolidColorBrush(AccountViews.ColorOf(store.AccountColorForKey(store.AccountKeyOfAlias(alias.Id)))) };
            item.Click += (_, _) =>
            {
                var before = draft.From;
                draft.From = alias.Id;
                // Another account (or an address with its own signature): that one's default signature comes with it.
                if (store.AccountKeyOfAlias(before) != store.AccountKeyOfAlias(alias.Id) || store.Signatures.ForAddress(alias.Email) != null)
                    draft.SignatureID = store.DefaultSignature(alias.Id);
                BuildFields();
                BuildSignature();
                store.DraftEdited();
            };
            menu.Items.Add(item);
        }
        button.Flyout = menu;
        return FieldRow("From", button);
    }

    FrameworkElement SubjectRow(Draft draft)
    {
        subject = new TextBox { Text = draft.Subject, PlaceholderText = "Subject", FontSize = Theme.Size(13.5), Padding = new Thickness(0, 6, 0, 5), MinHeight = 0 };
        Borderless(subject);
        subject.TextChanged += (_, _) =>
        {
            draft.Subject = subject.Text;
            store.DraftEdited();
        };
        return FieldRow("Subject", subject);
    }

    sealed class Suggestion(Person person)
    {
        public Person Person { get; } = person;
        public string Title => Person.DisplayName;
        public string Detail => Person.Name.Length > 0 ? Person.Email : "";
        public string Initial => Person.Initial;
        public SolidColorBrush Tint => new(Person.Color);
        public override string ToString() => Person.DisplayName;
    }

    static DataTemplate? suggestionTemplate;
    static DataTemplate SuggestionTemplate => suggestionTemplate ??= (DataTemplate)XamlReader.Load("""
        <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <Grid ColumnSpacing="9" Padding="0,4">
            <Grid.ColumnDefinitions><ColumnDefinition Width="24"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <Grid Width="24" Height="24">
              <Ellipse Stroke="{Binding Tint}" StrokeThickness="1.2" Opacity="0.7"/>
              <TextBlock Text="{Binding Initial}" Foreground="{Binding Tint}" FontSize="10.5" FontWeight="Medium"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <StackPanel Grid.Column="1" VerticalAlignment="Center">
              <TextBlock Text="{Binding Title}" FontSize="12.5" FontWeight="Medium" TextTrimming="CharacterEllipsis"/>
              <TextBlock Text="{Binding Detail}" FontSize="11" Opacity="0.6" TextTrimming="CharacterEllipsis"/>
            </StackPanel>
          </Grid>
        </DataTemplate>
        """);

    /// To, Cc or Bcc: addresses separated by commas, with the people you know suggested as you type.
    FrameworkElement AddressRow(string label, string prompt, string text, Action<string> set, Action<AutoSuggestBox> keep, bool copiesButton)
    {
        var box = new AutoSuggestBox
        {
            Text = text, PlaceholderText = prompt, FontSize = Theme.Size(13.5), UpdateTextOnSelect = false,
            ItemTemplate = SuggestionTemplate, MaxSuggestionListHeight = 260,
        };
        Borderless(box);
        keep(box);
        box.TextChanged += (_, e) =>
        {
            set(box.Text);
            store.DraftEdited();
            UpdateSend();
            BuildBottomBar();   // "Each person" depends on how many
            if (e.Reason != AutoSuggestionBoxTextChangeReason.UserInput) return;
            // What's being typed (after the last comma) against the people you know.
            var current = box.Text.Split(',').Last().Trim();
            if (current.Length == 0 || current.Contains('<')) { box.ItemsSource = null; return; }
            var already = MailStore.PeopleIn(box.Text).Select(p => p.Email.ToLowerInvariant()).ToHashSet();
            box.ItemsSource = store.SuggestPeople(current, already).Select(p => new Suggestion(p)).ToList();
        };
        box.QuerySubmitted += (_, e) =>
        {
            if (e.ChosenSuggestion is Suggestion chosen) Pick(box, chosen.Person);
            else if ((box.ItemsSource as List<Suggestion>)?.FirstOrDefault() is { } first && box.Text.Split(',').Last().Trim().Length > 0 && !box.Text.Split(',').Last().Contains('@'))
                Pick(box, first.Person);   // Enter picks the best match while a name is half typed
        };
        // Tab picks the best match too (then moves on).
        box.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Tab || !box.IsSuggestionListOpen || (box.ItemsSource as List<Suggestion>)?.FirstOrDefault() is not { } best) return;
            Pick(box, best.Person);
            e.Handled = true;
        };
        if (!copiesButton) return FieldRow(label, box);
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(box);
        var copies = Parts.Plain(Theme.Label("Cc Bcc", 11.5, color: Theme.Secondary), () => { showingCopies = true; BuildFields(); },
            "Copy people in, openly (Cc) or privately (Bcc)");
        copies.VerticalAlignment = VerticalAlignment.Center;
        copies.Margin = new Thickness(8, 0, 4, 0);
        Grid.SetColumn(copies, 1);
        grid.Children.Add(copies);
        return FieldRow(label, grid);
    }

    /// Puts the person in place of what was being typed, ready for the next.
    static void Pick(AutoSuggestBox box, Person person)
    {
        var parts = box.Text.Split(',').SkipLast(1).Select(p => p.Trim()).Where(p => p.Length > 0).ToList();
        var name = person.Name.Replace(",", " ").Replace("\"", "").Trim();
        parts.Add(name.Length == 0 ? person.Email : $"{name} <{person.Email}>");
        box.ItemsSource = null;
        box.Text = string.Join(", ", parts) + ", ";
        box.IsSuggestionListOpen = false;
    }

    /// Fields that sit straight on the page (no box of their own), as on the Mac.
    static void Borderless(Control control)
    {
        foreach (var key in new[] { "TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused",
                     "TextControlBorderBrush", "TextControlBorderBrushPointerOver", "TextControlBorderBrushFocused" })
            control.Resources[key] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        control.Resources["TextControlBorderThemeThickness"] = new Thickness(0);
        control.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        control.Resources["TextControlThemePadding"] = new Thickness(0, 6, 0, 5);
        control.BorderThickness = new Thickness(0);
    }

    // Formatting

    void BuildFormatBar()
    {
        formatBar.Children.Clear();
        void Add(string glyph, string tooltip, bool on, Action action)
        {
            // "1." for numbered lists (Segoe has no numbered-list icon); icons for the rest.
            FrameworkElement icon = char.IsDigit(glyph[0])
                ? Theme.Label(glyph, 11.5, FontWeights.SemiBold, on ? Theme.Blue : Theme.Secondary)
                : Theme.Icon(glyph, 12, on ? Theme.Blue : Theme.Secondary);
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            var box = new Border
            {
                Width = 26, Height = 24, CornerRadius = new CornerRadius(6), Child = icon,
                Background = on ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.12)) : Theme.Transparent,
            };
            formatBar.Children.Add(Parts.Plain(box, action, tooltip));
        }
        void Rule() => formatBar.Children.Add(new Rectangle { Width = 1, Height = 14, Fill = Theme.Divider, Margin = new Thickness(4, 0, 4, 0) });
        Add("", "Bold (Ctrl+B)", format.Bold, () => editor.Command("bold"));
        Add("", "Italic (Ctrl+I)", format.Italic, () => editor.Command("italic"));
        Add("", "Underline (Ctrl+U)", format.Underline, () => editor.Command("underline"));
        Rule();
        Add("", "Bulleted list (Ctrl+Shift+8)", format.List == "bullet", () => editor.Command("bullet"));
        Add("1.", "Numbered list (Ctrl+Shift+7)", format.List == "number", () => editor.Command("number"));
        if (format.List != null)
        {
            // In a list: sub-points (Tab and Shift+Tab do the same).
            Add("\uE290", "Back out a level (Shift+Tab)", false, () => editor.Command("outdent"));
            Add("\uE291", "Sub-point (Tab)", false, () => editor.Command("indent"));
        }
        Rule();
        Add("", "Add link (Ctrl+K)", false, () => _ = AskLinkAsync(null));
        Add("\uE75C", "Clear formatting (Ctrl+\\)", false, () => editor.Command("clear"));
        Rule();
        Add("", "Add a picture (or paste one)", false, () => _ = PickPicturesAsync());
    }

    /// The picture button: pictures from files, each put in where the cursor is.
    async Task PickPicturesAsync()
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary, ViewMode = PickerViewMode.Thumbnail };
        foreach (var type in new[] { ".jpg", ".jpeg", ".png", ".gif", ".heic", ".heif", ".webp", ".bmp", ".tif", ".tiff" }) picker.FileTypeFilter.Add(type);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WindowHandle());
        var files = await picker.PickMultipleFilesAsync();
        foreach (var file in files)
        {
            try { await editor.InsertPictureAsync(await File.ReadAllBytesAsync(file.Path)); }
            catch (Exception error) { ShowProblem($"Couldn't add {file.Name}: {error.Message}"); }
        }
    }

    /// The link prompt.
    async Task AskLinkAsync(string? current)
    {
        var box = new TextBox { Text = current ?? "", PlaceholderText = "https://example.com" };
        var stack = new StackPanel { Spacing = 8 };
        stack.Children.Add(box);
        stack.Children.Add(new TextBlock { Text = "Leave it empty to remove a link.", FontSize = 12, Opacity = 0.7 });
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = Theme.IsDark ? ElementTheme.Dark : ElementTheme.Light,
            Title = "Add Link", Content = stack, PrimaryButtonText = "Add", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };
        box.Loaded += (_, _) => box.Focus(FocusState.Programmatic);
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) editor.Command("link", box.Text.Trim());
        else editor.Focus();
    }

    // Attachments and signature

    void BuildAttachments()
    {
        attachments.Children.Clear();
        if (Shown is not { } draft) return;
        foreach (var file in draft.Attachments)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            row.Children.Add(Theme.Icon(Glyphs.Document, 11, Theme.Secondary));
            var name = Theme.Label(file.Name, 11);
            name.MaxWidth = 180;
            row.Children.Add(name);
            row.Children.Add(Theme.Label(file.Size, 11, color: Theme.Tertiary));
            row.Children.Add(Parts.Plain(Theme.Icon("", 12, Theme.Tertiary), () =>
            {
                draft.Attachments.Remove(file);
                BuildAttachments();
                store.DraftEdited();
            }, "Remove"));
            attachments.Children.Add(new Border
            {
                Height = 24, Padding = new Thickness(8, 0, 8, 0), CornerRadius = new CornerRadius(12), Background = Theme.Card,
                BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1), Child = row,
            });
        }
        attachments.Visibility = draft.Attachments.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        var total = draft.Attachments.Sum(a => (long)a.Data.Length) + draft.Pictures.Values.Sum(p => (long)p.Data.Length);
        ShowProblem(total > 25_000_000 ? "That's over Gmail's 25 MB limit; take something off before sending." : null);
    }

    async Task AttachAsync(IEnumerable<StorageFile> files)
    {
        if (Shown is not { } draft) return;
        foreach (var file in files)
        {
            try
            {
                var data = await File.ReadAllBytesAsync(file.Path);
                draft.Attachments.Add(new OutgoingFile { Name = file.Name, Type = OutgoingFile.TypeFor(file.Name), Data = data });
            }
            catch (Exception error) { ShowProblem($"Couldn't attach {file.Name}: {error.Message}"); return; }
        }
        BuildAttachments();
        store.DraftEdited();
    }

    async Task PickFilesAsync()
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WindowHandle());
        var files = await picker.PickMultipleFilesAsync();
        if (files.Count > 0) await AttachAsync(files);
    }

    IntPtr WindowHandle() => root.XamlRoot?.ContentIslandEnvironment?.AppWindowId is { } id && id.Value != 0
        ? Microsoft.UI.Win32Interop.GetWindowFromWindowId(id) : App.WindowHandle;

    /// Which signature this email ends with, and (in a window) a short preview of it.
    void BuildSignature()
    {
        signatureRow.Children.Clear();
        signatureRow.ColumnDefinitions.Clear();
        if (Shown is not { } draft) return;
        signatureRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        signatureRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var signature = store.Signatures.Find(draft.SignatureID);
        // Only the From account's own signatures (as on that account's page).
        var choices = store.SignatureChoices(draft.From);
        if (signature != null && !choices.Contains(signature)) choices.Insert(0, signature);
        if (choices.Count > 0)
        {
            var label = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            label.Children.Add(Theme.Icon("", 11, Theme.Secondary));
            label.Children.Add(Theme.Label(signature?.Name ?? "No signature", 11, color: Theme.Secondary));
            label.Children.Add(Theme.Icon("", 8, Theme.Secondary));
            var button = Parts.Plain(label, () => { });
            var menu = new MenuFlyout();
            void Choice(string text, Guid? id)
            {
                var item = new RadioMenuFlyoutItem { Text = text, GroupName = "signature", IsChecked = draft.SignatureID == id };
                item.Click += (_, _) => { draft.SignatureID = id; BuildSignature(); store.DraftEdited(); };
                menu.Items.Add(item);
            }
            Choice("No signature", null);
            foreach (var s in choices) Choice(s.Name, s.Id);
            button.Flyout = menu;
            signatureRow.Children.Add(button);
        }
        if (draft.Answering is { } answered && !inline)
        {
            var note = Theme.Label($"Replying to {answered.From.DisplayName}'s email of {answered.Date.LocalDateTime:d MMM}", 11, color: Theme.Tertiary);
            note.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(note, 1);
            signatureRow.Children.Add(note);
        }
        if (!inline)
        {
            signatureView?.Close();
            signatureView = null;
            signaturePreview.Child = null;
            if (signature != null)
            {
                signatureView = new HtmlMessage(_ => { });
                signatureView.View.MaxHeight = 92;
                signatureView.Surface = Theme.BackgroundColor;
                signatureView.Load(signature.Html, true, false, Theme.IsDark, false);
                signaturePreview.Child = signatureView.View;
                ToolTipService.SetToolTip(signaturePreview, "Your signature, added under what you write");
            }
            signaturePreview.Visibility = signature != null && laterPanel.Visibility != Visibility.Visible ? Visibility.Visible : Visibility.Collapsed;
        }
    }

    void ShowProblem(string? text)
    {
        problem.Text = text ?? "";
        problem.Visibility = text == null ? Visibility.Collapsed : Visibility.Visible;
    }

    // The bottom: discard, attach, Track, Notify; Send

    void BuildBottomBar()
    {
        bottomBar.Children.Clear();
        bottomBar.ColumnDefinitions.Clear();
        if (Shown is not { } draft) return;
        bottomBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bottomBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var tools = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        tools.Children.Add(Parts.IconButton(Glyphs.Delete, "Discard this draft (you can undo)", () => { store.DiscardDraft(); closeWindow?.Invoke(); }, 26, 12));
        tools.Children.Add(new Rectangle { Width = 1, Height = 16, Fill = Theme.Divider, Margin = new Thickness(2, 0, 2, 0) });
        var clip = new Border
        {
            Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Background = Theme.Card, BorderBrush = Theme.CardBorder,
            BorderThickness = new Thickness(1), Child = Theme.Icon(Glyphs.Attach, 12, Theme.Secondary),
        };
        ((FontIcon)clip.Child).HorizontalAlignment = HorizontalAlignment.Center;
        tools.Children.Add(Parts.Plain(clip, () => _ = PickFilesAsync(), "Attach files (or drop them here)"));
        tools.Children.Add(Pill("Track", draft.Track, true, () => { draft.Track = !draft.Track; BuildBottomBar(); store.DraftEdited(); },
            "Know when this email is opened and its links are clicked"));
        if (draft.Track)
            tools.Children.Add(Pill("Notify", draft.Notify, false, () => { draft.Notify = !draft.Notify; BuildBottomBar(); store.DraftEdited(); },
                "Tell me when it's opened"));
        // A tracked group email: tracked per person, or how to get that.
        if (store.TracksEachPerson(draft))
        {
            var each = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            each.Children.Add(Theme.Icon("", 11, Theme.Blue));
            each.Children.Add(Theme.Label("Each person", 11, color: Theme.Blue));
            ToolTipService.SetToolTip(each, "Each person gets their own copy (everyone still sees the same To and Cc), so you'll see who opened it");
            tools.Children.Add(each);
        }
        else if (store.CouldTrackEachPerson(draft))
        {
            var hint = Theme.Label("Sign in again to track each person", 11, color: Theme.Orange);
            ToolTipService.SetToolTip(hint, "Settings → Sign Out, then Sign in with Google, to allow Gmail's sending server");
            tools.Children.Add(hint);
        }
        bottomBar.Children.Add(tools);
        var send = SendButton();
        Grid.SetColumn(send, 1);
        bottomBar.Children.Add(send);
    }

    /// Track and Notify: a capsule, blue when on.
    static FrameworkElement Pill(string title, bool on, bool drop, Action action, string tooltip)
    {
        var color = on ? Theme.Blue : Theme.Secondary;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(drop ? Parts.Drop(11, on, Theme.Secondary) : Theme.Icon("\uEA8F", 11.5, color));
        row.Children.Add(Theme.Label(title, 12, FontWeights.Medium, color));
        var pill = new Border
        {
            Height = 26, Padding = new Thickness(10, 0, 10, 0), CornerRadius = new CornerRadius(13), Child = row,
            Background = on ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.12)) : Theme.Card,
            BorderBrush = on ? Theme.Transparent : Theme.CardBorder, BorderThickness = new Thickness(1),
        };
        return Parts.Plain(pill, action, tooltip);
    }

    Border? sendPill;

    /// Send, with an arrow for Send Later (one black capsule).
    FrameworkElement SendButton()
    {
        var text = Theme.ComposeText;
        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var words = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Padding = new Thickness(14, 0, 10, 0) };
        words.Children.Add(Theme.Label(sending ? "Sending…" : "Send", 12.5, FontWeights.SemiBold, text));
        if (store.ShowKeyHints) words.Children.Add(Theme.Label("Ctrl ↵", 10.5, color: new SolidColorBrush(Theme.WithOpacity(text.Color, 0.5))));
        var sendButton = Parts.Plain(new Border { Height = 28, Child = words, Background = Theme.Transparent }, () => _ = SendAsync(), "Send (Ctrl+Enter)");
        row.Children.Add(sendButton);
        row.Children.Add(new Rectangle { Width = 1, Height = 14, Fill = new SolidColorBrush(Theme.WithOpacity(text.Color, 0.25)) });
        var arrow = Theme.Icon(laterPanel.Visibility == Visibility.Visible ? "" : "", 10, text);
        arrow.HorizontalAlignment = HorizontalAlignment.Center;
        row.Children.Add(Parts.Plain(new Border { Width = 30, Height = 28, Child = arrow, Background = Theme.Transparent }, ToggleLater,
            "Send later (Ctrl+Shift+Enter)"));
        sendPill = new Border { CornerRadius = new CornerRadius(14), Background = Theme.Compose, Child = row };
        UpdateSend();
        return sendPill;
    }

    void UpdateSend()
    {
        if (sendPill == null || Shown is not { } draft) return;
        // Something to say: words, or just a picture.
        var ready = !sending && draft.To.Trim().Length > 0 && (draft.Text.Trim().Length > 0 || draft.BodyHtml.Contains("cid:", StringComparison.Ordinal));
        sendPill.Opacity = ready ? 1 : 0.45;
        sendPill.IsHitTestVisible = ready;
    }

    // Send Later

    void ToggleLater()
    {
        if (laterPanel.Visibility == Visibility.Visible) { laterPanel.Visibility = Visibility.Collapsed; }
        else
        {
            picked = LaterChoices()[2].Date;
            BuildLater();
            laterPanel.Visibility = Visibility.Visible;
        }
        if (!inline) signaturePreview.Visibility = laterPanel.Visibility == Visibility.Visible || store.Signatures.Find(Shown?.SignatureID) == null
            ? Visibility.Collapsed : Visibility.Visible;
        BuildBottomBar();
    }

    /// In 15 minutes; in an hour; tomorrow 8:00 and 13:00; Monday 8:00.
    static List<(string Title, DateTimeOffset Date)> LaterChoices()
    {
        var now = DateTimeOffset.Now;
        var tomorrow = new DateTimeOffset(DateTime.Today.AddDays(1));
        var untilMonday = ((int)DayOfWeek.Monday - (int)DateTime.Today.DayOfWeek + 7) % 7;
        var monday = DateTime.Today.AddDays(untilMonday == 0 ? 7 : untilMonday);   // the next Monday, never today
        return
        [
            ("In 15 minutes", NextQuarter(now.AddMinutes(14))), ("In an hour", now.AddHours(1)), ("Tomorrow morning", tomorrow.AddHours(8)),
            ("Tomorrow afternoon", tomorrow.AddHours(13)), ("Monday morning", new DateTimeOffset(monday.AddHours(8))),
        ];
    }

    /// The first quarter hour (:00, :15, :30, :45) at or after `date`.
    static DateTimeOffset NextQuarter(DateTimeOffset date)
    {
        var start = date.AddSeconds(-date.Second).AddMilliseconds(-date.Millisecond);
        return start.AddMinutes((15 - start.Minute % 15) % 15);
    }

    static bool SameMinute(DateTimeOffset a, DateTimeOffset b) => Math.Abs((a - b).TotalSeconds) < 60;

    static string DayName(DateTimeOffset date) =>
        date.Date == DateTime.Today ? "Today" : date.Date == DateTime.Today.AddDays(1) ? "Tomorrow" : date.LocalDateTime.ToString("dddd d MMM");

    /// Send Later, in the compose window's own style: quick times as chips, or a day and time, then Schedule. The email
    /// waits in Gmail as a draft and goes from whichever device is on.
    void BuildLater()
    {
        var stack = new StackPanel { Spacing = 10 };
        var top = new Grid();
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        title.Children.Add(Theme.Icon(Glyphs.Clock, 12, Theme.Primary));
        title.Children.Add(Theme.Label("Send later", 12.5, FontWeights.SemiBold));
        top.Children.Add(title);
        var close = Parts.Plain(Theme.Icon(Glyphs.Close, 11, Theme.Secondary), ToggleLater, "Close");
        Grid.SetColumn(close, 1);
        top.Children.Add(close);
        stack.Children.Add(top);

        var chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (name, date) in LaterChoices())
        {
            var on = SameMinute(picked, date);
            var words = new StackPanel { Spacing = 1 };
            words.Children.Add(Theme.Label(name, 12, FontWeights.Medium));
            words.Children.Add(Theme.Label(date.LocalDateTime.ToString("ddd") + " " + Format.Time(date), 10.5, color: Theme.Secondary));
            chips.Children.Add(Parts.Plain(new Border
            {
                Padding = new Thickness(10, 6, 10, 6), CornerRadius = new CornerRadius(9), Child = words,
                Background = on ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.12)) : Theme.Card,
                BorderBrush = on ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.5)) : Theme.CardBorder, BorderThickness = new Thickness(1),
            }, () => { picked = date; BuildLater(); }));
        }
        stack.Children.Add(new ScrollViewer
        {
            Content = chips, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollMode = ScrollMode.Enabled,
            VerticalScrollMode = ScrollMode.Disabled,
        });

        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        // The day: a calendar.
        var day = Parts.Plain(SoftPill(DayName(picked), ""), () => { });
        var calendar = new CalendarView { MinDate = DateTimeOffset.Now.Date, SelectionMode = CalendarViewSelectionMode.Single };
        var dayFlyout = new Flyout { Content = calendar };
        calendar.SelectedDatesChanged += (_, e) =>
        {
            if (e.AddedDates.FirstOrDefault() is { } chosen)
            {
                picked = new DateTimeOffset(chosen.Date.Add(picked.LocalDateTime.TimeOfDay));
                dayFlyout.Hide();
                BuildLater();
            }
        };
        day.Flyout = dayFlyout;
        row.Children.Add(day);
        // The time. Today: every 15 minutes from the next quarter hour. Other days: every half hour from 7:00 to 20:30.
        var time = Parts.Plain(SoftPill(Format.Time(picked), Glyphs.Clock), () => { });
        var times = new MenuFlyout();
        var today = picked.Date == DateTime.Today;
        var (from, to, step) = today ? (0, 23 * 60 + 45, 15) : (7 * 60, 20 * 60 + 30, 30);
        for (var minute = from; minute <= to; minute += step)
        {
            var at = new DateTimeOffset(picked.LocalDateTime.Date.AddMinutes(minute));
            if (at <= DateTimeOffset.Now.AddMinutes(1)) continue;
            var item = new MenuFlyoutItem { Text = Format.Time(at) };
            item.Click += (_, _) => { picked = at; BuildLater(); };
            times.Items.Add(item);
        }
        time.Flyout = times;
        Grid.SetColumn(time, 1);
        row.Children.Add(time);
        var schedule = Parts.Plain(new Border
        {
            Height = 28, Padding = new Thickness(14, 0, 14, 0), CornerRadius = new CornerRadius(14), Background = Theme.Compose,
            Child = Theme.Label("Schedule", 12.5, FontWeights.SemiBold, Theme.ComposeText),
        }, () => _ = ScheduleAsync());
        schedule.IsEnabled = !sending && picked > DateTimeOffset.Now;
        Grid.SetColumn(schedule, 3);
        row.Children.Add(schedule);
        stack.Children.Add(row);

        laterPanel.Child = stack;
        laterPanel.Padding = new Thickness(12);
        laterPanel.CornerRadius = new CornerRadius(10);
        laterPanel.BorderBrush = Theme.CardBorder;
        laterPanel.BorderThickness = new Thickness(1);
        if (inline) laterPanel.Background = new SolidColorBrush(Panel);
    }

    static Border SoftPill(string title, string glyph)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(Theme.Icon(glyph, 11, Theme.Secondary));
        row.Children.Add(Theme.Label(title, 12.5, FontWeights.Medium));
        row.Children.Add(Theme.Icon("", 8, Theme.Secondary));
        return new Border
        {
            Height = 28, Padding = new Thickness(10, 0, 10, 0), CornerRadius = new CornerRadius(14), Background = Theme.Card,
            BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1), Child = row,
        };
    }

    // Actions

    /// Everything typed so far into the draft (the editor reports on a short delay).
    async Task<Draft?> FlushAsync()
    {
        if (Shown is not { } draft) return null;
        var content = await editor.FlushAsync();
        (draft.BodyHtml, draft.Text, draft.Links) = (content.Html, content.Text, content.Links);
        if (to != null) draft.To = to.Text;
        if (cc != null) draft.Cc = cc.Text;
        if (bcc != null) draft.Bcc = bcc.Text;
        if (subject != null) draft.Subject = subject.Text;
        return draft;
    }

    async Task SendAsync()
    {
        if (sending || await FlushAsync() is not { } draft) return;
        if (draft.To.Trim().Length == 0 || (draft.Text.Trim().Length == 0 && !draft.BodyHtml.Contains("cid:", StringComparison.Ordinal))) return;
        sending = true;
        ShowProblem(null);
        BuildBottomBar();
        var result = await store.SendAsync(draft);
        sending = false;
        if (result != null) { ShowProblem(result); BuildBottomBar(); return; }
        closeWindow?.Invoke();
    }

    async Task ScheduleAsync()
    {
        if (sending || await FlushAsync() is not { } draft) return;
        sending = true;
        ShowProblem(null);
        var result = await store.ScheduleAsync(draft, picked);
        sending = false;
        if (result != null) { ShowProblem(result); BuildBottomBar(); return; }
        closeWindow?.Invoke();
    }

    /// Closes it, keeping what you wrote in Drafts (saved to Gmail).
    public async Task CloseAsync()
    {
        await FlushAsync();
        store.CloseDraft();
        closeWindow?.Invoke();
    }

    async Task PopOutAsync()
    {
        await FlushAsync();
        store.PopOutDraft();
    }
}
