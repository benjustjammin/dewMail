using DewMail.Model;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace DewMail.Views;

/// Writing an email (new, a forward, or a reply popped out): its own window, sized as you like, with the inbox still
/// usable beside it. Closing it (×, Close or Esc) keeps the draft in Drafts.
public sealed class ComposeWindow : Window
{
    readonly ComposeView view;
    bool closingByUs;

    public Draft? Shown => view.Shown;

    public ComposeWindow(MailStore store, Draft draft, ElementTheme theme)
    {
        view = new ComposeView(store, inline: false, CloseQuietly);
        var root = new Grid { RequestedTheme = theme, Background = Theme.Background };
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(32) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var titleBar = new Grid { Background = Theme.Transparent };
        root.Children.Add(titleBar);
        Grid.SetRow(view.Root, 1);
        root.Children.Add(view.Root);
        Content = root;

        ExtendsContentIntoTitleBar = true;
        SetTitleBar(titleBar);
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonForegroundColor = Theme.Primary.Color;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "DewMail.ico"));
        var scale = (App.WindowHandle != IntPtr.Zero ? GetDpiForWindow(App.WindowHandle) : 96) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(680 * scale), (int)(640 * scale)));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            // Never so small that Send is cut off.
            presenter.PreferredMinimumWidth = (int)(520 * scale);
            presenter.PreferredMinimumHeight = (int)(500 * scale);
        }
        // The window's ×: keep the draft, as Close does.
        AppWindow.Closing += (sender, e) =>
        {
            if (closingByUs) return;
            e.Cancel = true;
            _ = view.CloseAsync();
        };
        Load(draft);
    }

    public void Load(Draft draft)
    {
        Title = draft.ReplyTo != null ? "Reply" : draft.ForwardOf != null ? "Forward" : "New Email";
        view.Load(draft);
    }

    /// Closes the window (the store has already sent, kept or discarded the draft).
    public void CloseQuietly()
    {
        if (closingByUs) return;
        closingByUs = true;
        view.Release();
        Close();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr hwnd);
}
