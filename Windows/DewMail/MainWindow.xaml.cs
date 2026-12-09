using System.Runtime.InteropServices;
using DewMail.Model;
using DewMail.Views;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;
using Windows.UI;

namespace DewMail;

/// A slim top bar (the search centred, Settings on the right), the inbox, and the open conversation in a pane beside
/// it, as on the Mac.
public sealed partial class MainWindow : Window
{
    readonly MailStore store = new();
    readonly InboxView inbox;
    readonly ConversationView conversation;
    readonly DispatcherTimer undoTimer = new() { Interval = TimeSpan.FromMilliseconds(250) };
    bool closing;

    public MainWindow((string Thread, string? Action, string? Text)? launched = null)
    {
        InitializeComponent();
        inbox = new InboxView(store, Compose);
        conversation = new ConversationView(store, () => store.SelectedID, inWindow: false, store.Close)
        {
            PopOut = id => { ConversationWindow.Show(store, id, Root.ActualTheme); store.Close(); },
            PopOutMessage = (id, message) => ConversationWindow.Show(store, id, Root.ActualTheme, message),
        };
        ListHost.Child = inbox.Root;
        ConversationHost.Child = conversation.Root;

        SetUpWindow();
        SetUpSplitter();
        ApplyAppearance(Settings.Get("appearance", "system"));
        Root.ActualThemeChanged += (_, _) => { UpdateTheme(); Render(); };
        UpdateTheme();

        store.Changed += Render;
        SearchField.FontSize = Theme.Size(14);   // the text size from the start, not just when it changes
        UndoText.FontSize = UndoButton.FontSize = Theme.Size(13);
        // Text size (Settings → Appearance, and a little bigger in a big window, as on the Mac).
        Root.SizeChanged += (_, _) => TextScale.Fit(Root.ActualWidth);
        TextScale.Changed += () => DispatcherQueue.TryEnqueue(() =>
        {
            inbox.ResetRows();
            SearchField.FontSize = Theme.Size(14);
            UndoText.FontSize = UndoButton.FontSize = Theme.Size(13);
            Render();
        });
        store.ComposeRequested += () => DispatcherQueue.TryEnqueue(() => { PlaceCompose(); composeWindow?.Activate(); });
        // Read tracking: a notification when a tracked email is first opened; clicking one opens it here.
        store.TrackingNews += Notifications.TrackingNews;
        Notifications.Opened += id => DispatcherQueue.TryEnqueue(() => ShowThread(id));
        // A button on a new-mail notification (archive, read, delete, reply): done without opening anything.
        Notifications.Acted += (action, thread, text) => DispatcherQueue.TryEnqueue(() => _ = store.HandleNotificationAsync(action, thread, text));
        // Started by clicking a notification: its conversation, or what its button asked for.
        if (launched is { } start)
        {
            if (start.Action != null) Root.Loaded += (_, _) => _ = store.HandleNotificationAsync(start.Action, start.Thread, start.Text);
            else if (start.Thread.Length > 0) Root.Loaded += (_, _) => ShowThread(start.Thread);
        }
        // Debug (sample mode, screenshots): `--open t1` opens a conversation at launch; `--theme dark` for this run.
        var args = Environment.GetCommandLineArgs();
        if (Array.IndexOf(args, "--open") is var o and >= 0 && o + 1 < args.Length && store.Find(args[o + 1]) is { } opened) store.Open(opened);
        // Debug (sample mode): `--compose` starts a new email; `--reply` (with `--open t1`) a reply to it.
        if (MailStore.SampleOnly && args.Contains("--compose")) Root.Loaded += (_, _) => store.Compose();
        if (MailStore.SampleOnly && args.Contains("--reply") && store.Selected is { } replyTo) Root.Loaded += (_, _) => store.Compose(replyTo);
        // Debug (sample mode): `--notify t1` shows a tracking notification about that conversation.
        if (MailStore.SampleOnly && Array.IndexOf(args, "--notify") is var n and >= 0 && n + 1 < args.Length && store.Find(args[n + 1]) is { } noted)
            Notifications.TrackingNews(noted, noted.Messages.First(m => m.IsFromMe), "opened");
#if DEBUG
        // Debug builds only: `--check-names` writes how recipients and alerts come out; `--send-tracked-test` sends a
        // tracked email to "Test Person <your own address>" (checking the tracking server's "to").
        if (args.Contains("--check-names"))
        {
            string[] samples = ["Bob Smith <bob@example.com>", "\"Smith, Bob\" <bob@example.com>", "bob@example.com",
                "Bob Smith <bob@example.com>, sarah@example.com, Tom Jones <tom@example.com>", "=?utf-8?B?Sm9zw6kgR8OzbWV6?= <jose@example.com>",
                "=?iso-8859-1?Q?Ren=E9e_Dupont?= <renee@example.com>", "Nobody", "", "  , bob@example.com,  "];
            var lines = samples.Select(s => $"[{s}] -> [{MailStore.Names(s)}]").ToList();
            foreach (var (subject, to, person) in new (string, string, string?)[] { ("Quote for the rewire", "Bob Smith", null), ("", "Bob Smith", null),
                         ("Quote for the rewire", "", null), ("Quote for the rewire", "", "Bob Smith"), ("", "", "Bob Smith") })
                lines.AddRange(Tracker.AlertText(subject, to, person).Select(p => $"alert {p.Key}: {p.Value}"));
            File.WriteAllLines(Path.Combine(Path.GetTempPath(), "dew-names.txt"), lines);
        }
        if (args.Contains("--send-tracked-test") && store.IsSignedIn) Root.Loaded += async (_, _) =>
        {
            await Task.Delay(8000);   // signed in and synced
            var draft = new Draft
            {
                To = $"Test Person <{store.Account}>", Subject = "Dew Mail for Windows: tracking test", Track = true, Notify = false,
                BodyHtml = "<div>A test of the tracking server's recipient names. Safe to delete.</div>",
                Text = "A test of the tracking server's recipient names. Safe to delete.", From = store.DefaultAlias?.Id,
            };
            var problem = await store.SendAsync(draft);
            File.WriteAllText(Path.Combine(Path.GetTempPath(), "dew-send-test.txt"), problem ?? "queued");
        };
#endif
        // Debug (sample mode): `--popout t1 m1` opens one email in its own window.
        if (MailStore.SampleOnly && Array.IndexOf(args, "--popout") is var po and >= 0 && po + 2 < args.Length)
            Root.Loaded += (_, _) => ConversationWindow.Show(store, args[po + 1], Root.ActualTheme, args[po + 2]);
        if (MailStore.SampleOnly && Array.IndexOf(args, "--notify-mail") is var nm and >= 0 && nm + 1 < args.Length && store.Find(args[nm + 1]) is { } arrived)
            Notifications.NewMail(arrived);
        if (Array.IndexOf(args, "--theme") is var t and >= 0 && t + 1 < args.Length)
            Root.RequestedTheme = args[t + 1] == "dark" ? ElementTheme.Dark : ElementTheme.Light;
        Render();

        SearchField.TextChanged += (_, _) => store.SearchText = SearchField.Text;
        SearchField.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape) { SearchField.Text = ""; Root.Focus(FocusState.Programmatic); e.Handled = true; }
        };
        SearchField.GotFocus += (_, _) => SearchHint.Visibility = Visibility.Collapsed;
        SearchField.LostFocus += (_, _) => SearchHint.Visibility = store.ShowKeyHints ? Visibility.Visible : Visibility.Collapsed;
        SettingsButton.Click += (_, _) => OpenSettings();
        var shortcuts = new Flyout();
        shortcuts.Opening += (_, _) => shortcuts.Content = ShortcutsList();   // in the current light or dark
        ShortcutsButton.Flyout = shortcuts;
        UndoButton.Click += (_, _) => { if (store.PendingItems.LastOrDefault() is { } item) store.Undo(item.Id); };
        undoTimer.Tick += (_, _) => UpdateUndoBar();
        UpdateRestart.Click += (_, _) => _ = Updates.RestartNowAsync();
        UpdateLater.Click += (_, _) => { updateDismissed = true; UpdateUpdateBar(); };
        Updates.BeforeRestart = store.FlushPendingAsync;
        Updates.Changed += UpdateUpdateBar;
        Closed += (_, _) => Updates.Changed -= UpdateUpdateBar;
        UpdateUpdateBar();
#if DEBUG
        // Debug: `--update-bar 42` shows the bar downloading (at 42%), `--update-bar ready` ready.
        if (Array.IndexOf(args, "--update-bar") is var ub and >= 0 && ub + 1 < args.Length)
            Updates.Pretend(args[ub + 1]);
#endif

        Root.KeyDown += OnKey;
        Root.IsTabStop = true;
        Root.Loaded += (_, _) => Root.Focus(FocusState.Programmatic);
        HtmlMessage.KeyPressed += OnEmailKey;
        Closed += (_, _) => HtmlMessage.KeyPressed -= OnEmailKey;
        FocusManager.LostFocus += (_, _) => DispatcherQueue.TryEnqueue(KeepKeyboard);
        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) return;
            DispatcherQueue.TryEnqueue(KeepKeyboard);
            store.LookedAtInbox();   // what's here now isn't "new" any more (the taskbar number, if it counts new ones)
            _ = store.RefreshAsync();
        };
    }

    void SetUpWindow()
    {
        Title = "Dew Mail";
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "DewMail.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;

        // 1280 × 800 to start (as the Mac), never smaller than 900 × 520.
        var scale = GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(1280 * scale), (int)(800 * scale)));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)(900 * scale);
            presenter.PreferredMinimumHeight = (int)(520 * scale);
        }
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        AppWindow.Move(new PointInt32(area.X + (area.Width - AppWindow.Size.Width) / 2, area.Y + (area.Height - AppWindow.Size.Height) / 2));

        // The search and Settings take clicks; the rest of the bar drags the window.
        TitleBar.SizeChanged += (_, _) => UpdateDragRegions();
        TitleBar.Loaded += (_, _) => UpdateDragRegions();

        // Closing: anything waiting to be undone goes to Gmail first, so nothing's left half-done.
        AppWindow.Closing += async (_, e) =>
        {
            if (closing || (store.PendingItems.Count == 0)) return;
            e.Cancel = true;
            closing = true;
            await store.FlushPendingAsync();
            Close();
        };
    }

    [DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr hwnd);

    void UpdateDragRegions()
    {
        if (Content.XamlRoot is not { } root) return;
        var scale = root.RasterizationScale;
        RectInt32 Rect(FrameworkElement element)
        {
            var bounds = element.TransformToVisual(null).TransformBounds(new Windows.Foundation.Rect(0, 0, element.ActualWidth, element.ActualHeight));
            return new RectInt32((int)(bounds.X * scale), (int)(bounds.Y * scale), (int)(bounds.Width * scale), (int)(bounds.Height * scale));
        }
        InputNonClientPointerSource.GetForWindowId(AppWindow.Id)
            .SetRegionRects(NonClientRegionKind.Passthrough, [Rect(SearchBox), Rect(ShortcutsButton), Rect(SettingsButton)]);
    }

    void Render()
    {
        var paneOpen = store.Selected != null;
        // The conversation takes a little more than half when it's open (or the width you dragged it to); the list has
        // the window to itself otherwise.
        ListColumn.Width = new GridLength(1, GridUnitType.Star);
        DividerColumn.Width = new GridLength(paneOpen ? 1 : 0);
        SplitterHandle.Visibility = paneOpen ? Visibility.Visible : Visibility.Collapsed;
        SizePane();
        inbox.Render();
        conversation.Render();
        PlaceCompose();
        UpdateUndoBar();
        if (SearchField.Text != store.SearchText) SearchField.Text = store.SearchText;
        if (Content.XamlRoot is not { } xamlRoot || !ReferenceEquals(FocusManager.GetFocusedElement(xamlRoot), SearchField))
            SearchHint.Visibility = store.ShowKeyHints ? Visibility.Visible : Visibility.Collapsed;
    }

    // The divider

    /// The conversation pane's width once you've dragged the divider (0: automatic). Kept between launches.
    double paneWidth = Settings.Get("paneWidth", 0.0);
    double? dragFrom;
    double dragStartWidth;
    const double MinPane = 420, MinList = 340;

    void SizePane()
    {
        if (store.Selected == null) { PaneColumn.Width = new GridLength(0); return; }
        if (paneWidth <= 0) { PaneColumn.Width = new GridLength(1.08, GridUnitType.Star); return; }
        // Never so wide the list disappears, or so narrow the email's cramped (the window may have got smaller since).
        var room = Body.ActualWidth > 0 ? Body.ActualWidth - 1 - MinList : paneWidth;
        PaneColumn.Width = new GridLength(Math.Max(MinPane, Math.Min(paneWidth, room)));
    }

    void SetUpSplitter()
    {
        SplitterHandle.PointerPressed += (_, e) =>
        {
            dragFrom = e.GetCurrentPoint(Body).Position.X;
            dragStartWidth = PaneColumn.ActualWidth;
            SplitterHandle.CapturePointer(e.Pointer);
            e.Handled = true;
        };
        SplitterHandle.PointerMoved += (_, e) =>
        {
            if (dragFrom is not { } from) return;
            paneWidth = Math.Max(MinPane, Math.Min(dragStartWidth - (e.GetCurrentPoint(Body).Position.X - from), Body.ActualWidth - 1 - MinList));
            SizePane();
            e.Handled = true;
        };
        void End()
        {
            if (dragFrom == null) return;
            dragFrom = null;
            Settings.Set("paneWidth", paneWidth);
        }
        SplitterHandle.PointerReleased += (_, e) => { End(); SplitterHandle.ReleasePointerCaptures(); };
        SplitterHandle.PointerCaptureLost += (_, _) => End();
        // Double-click: back to automatic.
        SplitterHandle.DoubleTapped += (_, _) =>
        {
            paneWidth = 0;
            Settings.Set("paneWidth", 0.0);
            SizePane();
        };
        Body.SizeChanged += (_, _) => SizePane();
    }

    bool updateDismissed;

    /// A new version on its way, then ready: under the list, until you restart or say later (it then goes in when
    /// Dew Mail closes). Above the undo bar when that's showing too.
    void UpdateUpdateBar()
    {
        var downloading = Updates.DownloadingVersion;
        var ready = Updates.ReadyVersion;
        if (downloading == null && (ready == null || updateDismissed))
        {
            UpdateBar.Visibility = Visibility.Collapsed;
            return;
        }
        UpdateText.Text = downloading != null ? $"Downloading Dew Mail {downloading}… {Updates.Progress}%" : $"Dew Mail {ready} is ready";
        UpdateProgress.Visibility = downloading != null ? Visibility.Visible : Visibility.Collapsed;
        UpdateProgress.Value = Updates.Progress;
        UpdateRestart.Visibility = UpdateLater.Visibility = downloading == null ? Visibility.Visible : Visibility.Collapsed;
        UpdateBar.Padding = new Thickness(16, 0, downloading == null ? 6 : 16, 0);
        UpdateBar.Margin = new Thickness(0, 0, 0, UndoBar.Visibility == Visibility.Visible ? 64 : 18);
        UpdateBar.Visibility = Visibility.Visible;
    }

    void UpdateUndoBar()
    {
        if (UpdateBar.Visibility == Visibility.Visible)
            UpdateBar.Margin = new Thickness(0, 0, 0, store.PendingItems.Count > 0 ? 64 : 18);
        if (store.PendingItems.LastOrDefault() is not { } item)
        {
            UndoBar.Visibility = Visibility.Collapsed;
            undoTimer.Stop();
            return;
        }
        var left = Math.Max((int)Math.Ceiling((item.Deadline - DateTimeOffset.Now).TotalSeconds), 0);
        UndoText.Text = $"{item.Title} · {left}s";
        UndoBar.Visibility = Visibility.Visible;
        if (!undoTimer.IsEnabled) undoTimer.Start();
    }

    void UpdateTheme()
    {
        Theme.IsDark = Root.ActualTheme == ElementTheme.Dark;
        UndoBar.Background = UpdateBar.Background = Theme.Compose;
        UndoText.Foreground = UpdateText.Foreground = UpdateLaterIcon.Foreground = Theme.ComposeText;
        SearchHint.Background = Theme.Chip;
        var foreground = Theme.IsDark ? Colors.White : Color.FromArgb(255, 0x1C, 0x1C, 0x1E);
        AppWindow.TitleBar.ButtonForegroundColor = foreground;
        AppWindow.TitleBar.ButtonHoverForegroundColor = foreground;
        AppWindow.TitleBar.ButtonHoverBackgroundColor = Theme.WithOpacity(foreground, 0.08);
        AppWindow.TitleBar.ButtonInactiveForegroundColor = Theme.WithOpacity(foreground, 0.45);
    }

    /// Light or dark (Settings → Appearance): following Windows, or always one.
    void ApplyAppearance(string choice)
    {
        Settings.Set("appearance", choice);
        Root.RequestedTheme = choice switch { "light" => ElementTheme.Light, "dark" => ElementTheme.Dark, _ => ElementTheme.Default };
    }

    /// The Mac's single-key shortcuts: on the row under the pointer, else the open conversation. Not while typing.
    void OnKey(object sender, KeyRoutedEventArgs e)
    {
        if (FocusManager.GetFocusedElement(Content.XamlRoot) is TextBox) return;
        var ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        var shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (HandleKey(e.Key, ctrl, shift)) e.Handled = true;
    }

    /// A shortcut from an email in this window (it had the keyboard, having been clicked in).
    void OnEmailKey(HtmlMessage email, VirtualKey key, bool ctrl, bool shift)
    {
        if (Content.XamlRoot is { } root && ReferenceEquals(email.View.XamlRoot, root)) HandleKey(key, ctrl, shift);
    }

    /// The keyboard shortcuts. False: not one of them.
    bool HandleKey(VirtualKey key, bool ctrl, bool shift)
    {
        var target = inbox.HoveredID ?? store.SelectedID;
        switch (key)
        {
            case VirtualKey.K when ctrl:
            case VirtualKey.F when ctrl:
            case (VirtualKey)191 when !ctrl:   // "/"
                SearchField.Focus(FocusState.Keyboard);
                break;
            case (VirtualKey)188 when ctrl:   // Ctrl+,
                OpenSettings();
                break;
            case (VirtualKey)191 when ctrl:   // Ctrl+/
                ShortcutsButton.Flyout.ShowAt(ShortcutsButton);
                break;
            case VirtualKey.R when ctrl && shift:
            case VirtualKey.F5:
                _ = store.RefreshAsync();
                break;
            case VirtualKey.Escape:
                if (store.SelectedID != null) store.Close(); else if (store.SearchText.Length > 0) store.SearchText = "";
                break;
            case VirtualKey.J or VirtualKey.Down when !ctrl:
                Move(1);
                break;
            case VirtualKey.K or VirtualKey.Up when !ctrl:
                Move(-1);
                break;
            case VirtualKey.E when target != null:
                store.Archive(target);
                break;
            case VirtualKey.S when target != null && !ctrl:
                store.ToggleStar(target);
                break;
            case VirtualKey.U when target != null:
                store.ToggleRead(target);
                break;
            case VirtualKey.Delete or VirtualKey.Back when target != null:
                store.Delete(target);
                break;
            case VirtualKey.C when !ctrl:
            case VirtualKey.N when ctrl:
                Compose();
                break;
            case VirtualKey.R when target != null && !ctrl && store.Find(target) is { } replying:
                store.Compose(replying);
                break;
            case VirtualKey.A when target != null && !ctrl && store.Find(target) is { } all:
                store.Compose(all, all: store.CanReplyAll(all));
                break;
            case VirtualKey.F when target != null && !ctrl && store.Find(target) is { } forwarding:
                _ = store.ForwardAsync(forwarding);
                break;
            case VirtualKey.Z when ctrl:
                if (store.PendingItems.LastOrDefault() is { } item) store.Undo(item.Id);
                break;
            default:
                return false;
        }
        return true;
    }

    /// The keyboard back to the window when nothing has it: a button that had it was redrawn away (the conversation
    /// and list redraw as mail changes), or a compose box closed. Otherwise shortcuts would stop until you clicked.
    void KeepKeyboard()
    {
        if (Content.XamlRoot is not { } root || FocusManager.GetFocusedElement(root) != null) return;
        if (GetForegroundWindow() != WinRT.Interop.WindowNative.GetWindowHandle(this)) return;   // another window has it
        Root.Focus(FocusState.Programmatic);
    }

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    /// J and K: the next or previous conversation.
    void Move(int step)
    {
        var list = store.VisibleThreads;
        if (list.Count == 0) return;
        var index = list.FindIndex(t => t.Id == store.SelectedID);
        var next = index < 0 ? 0 : Math.Clamp(index + step, 0, list.Count - 1);
        store.Open(list[next]);
    }

    /// A new email (its own window).
    void Compose() => store.Compose();

    ComposeWindow? composeWindow;
    ComposeView? inlineCompose;

    /// Where the email being written shows: its own window, or (a reply) at the bottom of its conversation.
    void PlaceCompose()
    {
        var draft = store.Draft;
        if (store.IsComposing && draft != null)
        {
            if (composeWindow == null)
            {
                composeWindow = new ComposeWindow(store, draft, Root.ActualTheme);
                composeWindow.Closed += (_, _) => composeWindow = null;
                composeWindow.Activate();
            }
            else if (composeWindow.Shown != draft) composeWindow.Load(draft);
        }
        else if (composeWindow != null)
        {
            var closing = composeWindow;
            composeWindow = null;
            closing.CloseQuietly();
        }

        var inline = draft != null && !store.IsComposing && draft.ReplyTo?.Id == store.SelectedID;
        if (inline)
        {
            if (inlineCompose == null)
            {
                inlineCompose = new ComposeView(store, inline: true);
                InlineComposeHost.Child = inlineCompose.Root;
            }
            if (inlineCompose.Shown != draft) inlineCompose.Load(draft!);
        }
        else if (inlineCompose != null)
        {
            InlineComposeHost.Child = null;
            inlineCompose.Release();
            inlineCompose = null;
        }
    }

    /// Brings the window forward with a conversation open (a clicked notification).
    void ShowThread(string id)
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        Activate();
        SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(this));
        if (store.Find(id) is { } thread) store.Open(thread);
    }

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hwnd);

    /// The keyboard shortcuts, as the Mac lists them (Ctrl for ⌘). Writing's arrive with writing.
    static FrameworkElement ShortcutsList()
    {
        var groups = Shortcuts.Groups;
        var stack = new StackPanel { Spacing = 14, Width = 330 };
        stack.Children.Add(Theme.Label("Keyboard shortcuts", 14, FontWeights.SemiBold));
        foreach (var (title, items) in groups)
        {
            var group = new StackPanel { Spacing = 6 };
            var heading = Theme.Label(title, 11, FontWeights.Medium, Theme.Secondary);
            heading.TextWrapping = TextWrapping.Wrap;
            group.Children.Add(heading);
            foreach (var (what, keys) in items)
            {
                var row = new Grid();
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(Theme.Label(what, 12.5));
                var caps = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3 };
                foreach (var key in keys.Split("  ", StringSplitOptions.RemoveEmptyEntries))
                {
                    caps.Children.Add(new Border
                    {
                        MinWidth = 20, Height = 20, Padding = new Thickness(5, 0, 5, 0), CornerRadius = new CornerRadius(5),
                        Background = Theme.PrimaryFaded(0.07),
                        Child = new TextBlock
                        {
                            Text = key, FontSize = Theme.Size(11), FontWeight = FontWeights.Medium, Foreground = Theme.Primary,
                            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                        },
                    });
                }
                Grid.SetColumn(caps, 1);
                row.Children.Add(caps);
                group.Children.Add(row);
            }
            stack.Children.Add(group);
        }
        return stack;
    }

    /// Settings, in its own window (the gear, or Ctrl+,).
    void OpenSettings() => SettingsWindow.Show(store, Root.ActualTheme, ApplyAppearance);
}