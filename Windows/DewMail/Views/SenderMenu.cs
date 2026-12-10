using DewMail.Model;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DewMail.Views;

/// Mute and Block in a menu (an email's reply menu, a conversation's right-click menu), as the Mac's: Mute or Unmute,
/// and Block… (which asks first) or Unblock, by the sender's first name.
public static class SenderMenu
{
    public static void Add(MenuFlyout menu, MailStore store, Person person, Func<XamlRoot?> root)
    {
        var rule = store.Senders.RuleFor(person.Email);
        var who = person.Name.Length == 0 ? person.Email : person.Name.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? person.Name;
        void Item(string text, string glyph, Action run)
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => run();
            menu.Items.Add(item);
        }
        if (rule == SenderRules.Mute) Item($"Unmute {who}", "", () => store.SetSenderRule(null, person));
        else if (rule != SenderRules.Block) Item($"Mute {who}", "", () => store.SetSenderRule(SenderRules.Mute, person));
        if (rule == SenderRules.Block) Item($"Unblock {who}", "", () => store.SetSenderRule(null, person));
        else Item($"Block {who}…", "", () => _ = ConfirmBlockAsync(store, person, root()));
    }

    /// "Block Bob?": what it does, then Block (in red) or Cancel.
    public static async Task ConfirmBlockAsync(MailStore store, Person person, XamlRoot? root)
    {
        if (root == null) return;
        var block = new Style(typeof(Button));
        block.Setters.Add(new Setter(Control.BackgroundProperty, Theme.Red));
        block.Setters.Add(new Setter(Control.ForegroundProperty, new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.White)));
        var dialog = new ContentDialog
        {
            XamlRoot = root, RequestedTheme = Theme.IsDark ? ElementTheme.Dark : ElementTheme.Light,
            Title = $"Block {person.DisplayName}?",
            Content = new TextBlock
            {
                Text = $"Emails from {person.Email} will go straight to the Bin, on all your devices. Their conversations in your inbox go there now. Unblock them in Settings › Inbox.",
                TextWrapping = TextWrapping.Wrap,
            },
            PrimaryButtonText = "Block", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.None,
            PrimaryButtonStyle = block,
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) store.BlockSender(person);
    }
}
