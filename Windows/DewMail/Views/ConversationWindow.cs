using DewMail.Model;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;
using Windows.System;

namespace DewMail.Views;

/// A conversation popped out of the pane into its own window. Closes itself if the conversation goes (deleted or
/// archived), as on the Mac.
public sealed class ConversationWindow : Window
{
    readonly MailStore store;
    readonly string id;
    readonly ConversationView view;
    readonly Grid root;
    static readonly Dictionary<string, ConversationWindow> Open = [];

    /// A conversation in its own window, or (message) just one email from it.
    public static void Show(MailStore store, string id, ElementTheme theme, string? message = null)
    {
        var key = message == null ? id : id + "/" + message;
        if (Open.TryGetValue(key, out var existing)) { existing.Activate(); return; }
        var window = new ConversationWindow(store, id, theme, message);
        Open[key] = window;
        window.Closed += (_, _) => Open.Remove(key);
        window.Activate();
    }

    ConversationWindow(MailStore store, string id, ElementTheme theme, string? message)
    {
        this.store = store;
        this.id = id;
        view = new ConversationView(store, () => id, inWindow: true, Close, message);
        root = new Grid { RequestedTheme = theme, Background = Theme.Background };
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(40) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var titleBar = new Grid { Background = Theme.Transparent };
        root.Children.Add(titleBar);
        Grid.SetRow(view.Root, 1);
        root.Children.Add(view.Root);
        Content = root;

        // The subject; for one email from further up, whose it is and when (as the Mac titles it).
        var thread = store.Find(id);
        var shown = message != null ? thread?.Messages.FirstOrDefault(m => m.Id == message) : null;
        Title = shown != null && thread != null
            ? $"{(shown.IsFromMe ? "You" : shown.From.DisplayName)}, {Format.Full(shown.Date)}: {thread.Subject}"
            : thread?.Subject ?? "Conversation";
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(titleBar);
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonForegroundColor = Theme.Primary.Color;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "DewMail.ico"));
        var scale = (App.WindowHandle != IntPtr.Zero ? GetDpiForWindow(App.WindowHandle) : 96) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(760 * scale), (int)(820 * scale)));

        root.KeyDown += (_, e) => { if (e.Key == VirtualKey.Escape) { Close(); e.Handled = true; } };
        root.Loaded += (_, _) => root.Focus(FocusState.Programmatic);
        store.Changed += Changed;
        Closed += (_, _) =>
        {
            store.Changed -= Changed;
            view.Release();   // frees its emails
        };
        store.EnsureLoaded(id);
        view.Render();
    }

    void Changed()
    {
        if (store.Find(id) == null || store.IsHidden(id)) { Close(); return; }
        Theme.IsDark = root.ActualTheme == ElementTheme.Dark;
        view.Render();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr hwnd);
}
