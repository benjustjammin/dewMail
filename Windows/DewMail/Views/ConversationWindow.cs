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

    public static void Show(MailStore store, string id, ElementTheme theme)
    {
        if (Open.TryGetValue(id, out var existing)) { existing.Activate(); return; }
        var window = new ConversationWindow(store, id, theme);
        Open[id] = window;
        window.Activate();
    }

    ConversationWindow(MailStore store, string id, ElementTheme theme)
    {
        this.store = store;
        this.id = id;
        view = new ConversationView(store, () => id, inWindow: true, Close);
        root = new Grid { RequestedTheme = theme, Background = Theme.Background };
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(40) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var titleBar = new Grid { Background = Theme.Transparent };
        root.Children.Add(titleBar);
        Grid.SetRow(view.Root, 1);
        root.Children.Add(view.Root);
        Content = root;

        Title = store.Find(id)?.Subject ?? "Conversation";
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
            Open.Remove(id);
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
