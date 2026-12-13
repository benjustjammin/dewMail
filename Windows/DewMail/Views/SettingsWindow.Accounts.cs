using DewMail.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace DewMail.Views;

/// Settings › Account: every account in one list, each with its own page (colour, name, addresses, signatures, its
/// app password, and signing out or removing it), and Add Account. As the Mac's AccountsSection and AccountDetailView.
public sealed partial class SettingsWindow
{
    /// The list: the Google one (signed in with Google) and the others, each with its mark and colour; Add Account.
    void AccountsGroup()
    {
        var rows = new List<FrameworkElement>();
        var several = store.HasSeveralAccounts;
        if (store.HasGoogle || MailStore.SampleOnly)
            rows.Add(AccountRow(null, store.AccountName(""), "Main account", several ? MailAccount.PrimaryColor : null, null, ""));
        foreach (var account in store.OtherAccounts)
        {
            var warning = account.Password == null
                ? account.Kind == MailAccount.AccountKind.Google ? "Signed out: add it again to sign in" : "Password needed" : null;
            rows.Add(AccountRow(account.Kind, account.Email, AccountViews.KindDescription(account), several ? account.Color : null, warning, account.Id));
        }
        var add = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        add.Children.Add(Theme.Icon("", 13, Theme.Blue));
        add.Children.Add(Theme.Label("Add Account…", 13, FontWeights.Medium, Theme.Blue));
        var addRow = new Border { Padding = new Thickness(14, 12, 12, 12), Background = Theme.Transparent, Child = add };
        rows.Add(Parts.Plain(addRow, () => _ = AddAccountAsync()));
        foreach (var problem in store.AccountProblems)
        {
            var line = Theme.Label("⚠ " + problem, 11.5, color: Theme.Orange);
            line.TextWrapping = TextWrapping.Wrap;
            rows.Add(new Border { Padding = new Thickness(14, 6, 12, 8), Child = line });
        }
        Group("Accounts", !store.IsSignedIn && !MailStore.SampleOnly
                ? "You're seeing sample mail until you add an account."
                : "Choose an account for its colour, addresses and signatures. All Inboxes shows every account together, each marked with its colour; switch to one from the title.",
            rows.ToArray());
    }

    FrameworkElement AccountRow(MailAccount.AccountKind? kind, string email, string detail, uint? color, string? warning, string key)
    {
        var grid = new Grid { Padding = new Thickness(12, 9, 12, 9), ColumnSpacing = 11, Background = Theme.Transparent };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var icon = AccountViews.ProviderIcon(kind, 30);
        icon.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(icon);
        var words = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        var top = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var address = Theme.Label(email, 13);
        address.TextTrimming = TextTrimming.CharacterEllipsis;
        top.Children.Add(address);
        if (color is { } c) top.Children.Add(AccountViews.Dot(c));
        words.Children.Add(top);
        words.Children.Add(Theme.Label(warning ?? detail, 11.5, color: warning == null ? Theme.Secondary : Theme.Orange));
        Grid.SetColumn(words, 1);
        grid.Children.Add(words);
        var chevron = Theme.Icon("", 11, Theme.Secondary);
        chevron.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(chevron, 2);
        grid.Children.Add(chevron);
        var hover = new Border { Child = grid, Background = Theme.Transparent };
        Parts.Hoverable(hover, Theme.Transparent, Theme.Hover);
        var button = Parts.Plain(hover, () => Go("account:" + key));
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        return button;
    }

    FrameworkElement BackToAccounts()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(4, 4, 0, 4) };
        row.Children.Add(Theme.Icon("", 11, Theme.Blue));
        row.Children.Add(Theme.Label("Accounts", 12.5, color: Theme.Blue));
        var button = Parts.Plain(row, () => Go("account"));
        button.HorizontalAlignment = HorizontalAlignment.Left;
        return button;
    }

    string AccountPageTitle(string key)
    {
        if (key.Length == 0) return "Main Account";
        return store.OtherAccounts.FirstOrDefault(a => a.Id == key) is { } account
            ? account.Kind == MailAccount.AccountKind.Google ? "Gmail" : account.KindName : "Account";
    }

    /// One account's own page. `key`: "" for the main (Google sign-in) account.
    void AccountDetailPage(string key)
    {
        var isMain = key.Length == 0;
        var account = store.OtherAccounts.FirstOrDefault(a => a.Id == key);
        if (!isMain && account == null) { Go("account"); return; }
        var email = isMain ? store.AccountName("") : account!.Email;

        // Its mark, address and what it is.
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Padding = new Thickness(14, 12, 12, 12) };
        head.Children.Add(AccountViews.ProviderIcon(isMain ? null : account!.Kind, 40));
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        words.Children.Add(Theme.Label(email, 15, FontWeights.SemiBold));
        words.Children.Add(Theme.Label(isMain ? "Main account · Google" : AccountViews.KindDescription(account!), 11.5, color: Theme.Secondary));
        head.Children.Add(words);
        Group(null, null, head);

        var swatches = AccountViews.Swatches(isMain ? MailAccount.PrimaryColorIndex : account!.ColorIndex, index => store.SetColor(index, key));
        Group("Colour", "Marks this account's emails in All Inboxes.", new Border { Padding = new Thickness(10, 8, 10, 8), Child = swatches });

        // Every address that's this account's (the main one has Gmail's "Send mail as" too).
        var addresses = isMain
            ? store.Aliases.Where(a => store.AccountKeyOfAlias(a.Id).Length == 0).ToList()
            : store.Aliases.Where(a => a.Id == email.ToLowerInvariant()).ToList();
        if (account is { Kind: not MailAccount.AccountKind.Google })
        {
            var name = new TextBox { Text = account.Name, PlaceholderText = "Shown on emails you send", MinWidth = 240 };
            name.LostFocus += (_, _) => { if (name.Text.Trim() != account.Name) store.SetName(name.Text.Trim(), key); };
            Group("Name", null, Row("Your name", name));
            var help = account.Kind == MailAccount.AccountKind.ICloud ? "Make an app-specific password at account.apple.com › Sign-In and Security." : null;
            Group(null, "If you've revoked this one or made a new one." + (help != null ? " " + help : ""),
                Row("App password", Action("Change App Password…", () => _ = ChangePasswordAsync(account))));
        }
        else if (addresses.Count > 1 || (isMain && addresses.Count > 0))
        {
            Group("Addresses", "From Gmail's \"Send mail as\". Replies go from the address the email was sent to; choose any address as you write.",
                addresses.Select(a => (FrameworkElement)Row(a.Name.Length == 0 ? a.Email : a.Name,
                    a.IsDefault && isMain ? Theme.Label("Default", 11.5, color: Theme.Secondary) : null, a.Name.Length == 0 ? null : a.Email)).ToArray());
        }

        SignaturesGroup(key, isMain ? null : email, canImport: isMain || account?.Kind == MailAccount.AccountKind.Google);

        var end = isMain
            ? Action("Sign Out", () => _ = ConfirmAsync($"Sign out of {email}?", "Its emails leave Dew Mail on this PC until you sign in again.", "Sign Out",
                () => { store.SignOut(); Go("account"); }), destructive: true)
            : Action("Remove Account", () => _ = ConfirmAsync($"Remove {email} from Dew Mail?", "Its emails stay in the account; Dew Mail stops showing them on this PC.",
                "Remove", () => { store.RemoveAccount(key); Go("account"); }), destructive: true);
        if (isMain && !store.HasGoogle) end = Action("Sign in with Google", () => _ = SignInAsync());
        var endRow = new Border { Padding = new Thickness(14, 10, 12, 10), Child = end };
        Group(null, null, endRow);
    }

    async Task ConfirmAsync(string title, string message, string action, System.Action run)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.ActualTheme, Title = title, Content = message,
            PrimaryButtonText = action, CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.None,
        };
        dialog.PrimaryButtonStyle = RedButtonStyle();
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) run();
    }

    static Style RedButtonStyle()
    {
        var style = new Style(typeof(Button));
        style.Setters.Add(new Setter(Control.ForegroundProperty, Theme.Red));
        return style;
    }

    // Adding an account

    /// Add Account: pick the provider, then sign in (Google) or give the address and an app password (the rest).
    async Task AddAccountAsync()
    {
        var list = new StackPanel { Spacing = 4, Width = 420 };
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.ActualTheme, Title = "Add Account", CloseButtonText = "Cancel",
        };
        var problem = Theme.Label("", 12, color: Theme.Orange);
        problem.TextWrapping = TextWrapping.Wrap;
        MailAccount.AccountKind? chosen = null;
        var signingIn = false;
        foreach (var (kind, title, subtitle) in new (MailAccount.AccountKind? Kind, string Title, string Subtitle)[]
                 {
                     (null, "Google", "Gmail or Google Workspace"),
                     (MailAccount.AccountKind.ICloud, "iCloud", "Your @icloud.com, @me.com or @mac.com address"),
                     (MailAccount.AccountKind.Other, "Other Mail Account", "Any mailbox with IMAP and SMTP"),
                 })
        {
            var grid = new Grid { ColumnSpacing = 12, Padding = new Thickness(8, 8, 8, 8), Background = Theme.Transparent, CornerRadius = new CornerRadius(8) };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.Children.Add(AccountViews.ProviderIcon(kind ?? MailAccount.AccountKind.Google, 34));
            var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 1 };
            words.Children.Add(Theme.Label(title, 13.5));
            words.Children.Add(Theme.Label(subtitle, 11.5, color: Theme.Secondary));
            Grid.SetColumn(words, 1);
            grid.Children.Add(words);
            var chevron = Theme.Icon("", 11, Theme.Secondary);
            chevron.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(chevron, 2);
            grid.Children.Add(chevron);
            var hover = new Border { Child = grid, Background = Theme.Transparent, CornerRadius = new CornerRadius(8) };
            Parts.Hoverable(hover, Theme.Transparent, Theme.Hover);
            var button = Parts.Plain(hover, () =>
            {
                if (signingIn) return;
                if (kind != null) { chosen = kind; dialog.Hide(); return; }
                _ = Google();
            });
            button.HorizontalAlignment = HorizontalAlignment.Stretch;
            button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            list.Children.Add(button);

            async Task Google()
            {
                signingIn = true;
                problem.Foreground = Theme.Secondary;
                problem.Text = "Finish signing in in your browser… Google may say it hasn't verified Dew Mail: choose Continue.";
                try
                {
                    if (store.HasGoogle || MailStore.SampleOnly) await store.AddGoogleAccountAsync();
                    else await store.SignInAsync();
                    dialog.Hide();
                    Go("account");
                }
                catch (Exception error)
                {
                    problem.Foreground = Theme.Orange;
                    problem.Text = error.Message;
                }
                signingIn = false;
            }
        }
        var footer = Theme.Label("Google accounts sign in with Google. iCloud and other mailboxes use an app password, made in your Apple account or with your provider. " +
                                 "Sign-ins and passwords are kept in Windows Credential Manager.", 11.5, color: Theme.Secondary);
        footer.TextWrapping = TextWrapping.Wrap;
        footer.Margin = new Thickness(4, 8, 4, 0);
        list.Children.Add(footer);
        list.Children.Add(problem);
        dialog.Content = list;
        await dialog.ShowAsync();
        if (chosen is { } picked) await PasswordAccountAsync(picked);
    }

    /// The address, your name and an app password (and the servers, for other providers), checked before it's added.
    async Task PasswordAccountAsync(MailAccount.AccountKind kind)
    {
        var stack = new StackPanel { Spacing = 10, Width = 440 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        head.Children.Add(AccountViews.ProviderIcon(kind, 40));
        var intro = Theme.Label(kind == MailAccount.AccountKind.ICloud
            ? "Your iCloud address and an app-specific password (account.apple.com › Sign-In and Security › App-Specific Passwords)."
            : "Your address and password. The servers are guessed from the address; change them if your provider says otherwise.", 12, color: Theme.Secondary);
        intro.TextWrapping = TextWrapping.Wrap;
        intro.MaxWidth = 380;
        intro.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(intro);
        stack.Children.Add(head);
        var email = new TextBox { Header = "Address", PlaceholderText = kind == MailAccount.AccountKind.ICloud ? "you@icloud.com" : "you@example.com" };
        var name = new TextBox { Header = "Your name", PlaceholderText = "Shown on emails you send" };
        var password = new PasswordBox { Header = kind == MailAccount.AccountKind.ICloud ? "App-specific password" : "Password",
            PlaceholderText = kind == MailAccount.AccountKind.ICloud ? "xxxx-xxxx-xxxx-xxxx" : "" };
        stack.Children.Add(email);
        stack.Children.Add(name);
        stack.Children.Add(password);
        TextBox? imapHost = null, imapPort = null, smtpHost = null, smtpPort = null, user = null;
        if (kind == MailAccount.AccountKind.Other)
        {
            Grid Pair(TextBox host, TextBox port)
            {
                var grid = new Grid { ColumnSpacing = 8 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
                grid.Children.Add(host);
                Grid.SetColumn(port, 1);
                grid.Children.Add(port);
                return grid;
            }
            imapHost = new TextBox { Header = "Incoming (IMAP) server", PlaceholderText = "imap.example.com" };
            imapPort = new TextBox { Header = "Port", Text = "993" };
            smtpHost = new TextBox { Header = "Outgoing (SMTP) server", PlaceholderText = "smtp.example.com" };
            smtpPort = new TextBox { Header = "Port", Text = "587" };
            user = new TextBox { Header = "User name (if it isn't the address)", PlaceholderText = "Optional" };
            stack.Children.Add(Pair(imapHost, imapPort));
            stack.Children.Add(Pair(smtpHost, smtpPort));
            stack.Children.Add(user);
            email.TextChanged += (_, _) =>
            {
                var domain = email.Text.Split('@').ElementAtOrDefault(1) ?? "";
                imapHost.PlaceholderText = domain.Length > 0 ? "imap." + domain : "imap.example.com";
                smtpHost.PlaceholderText = domain.Length > 0 ? "smtp." + domain : "smtp.example.com";
            };
        }
        var problem = Theme.Label("", 12, color: Theme.Orange);
        problem.TextWrapping = TextWrapping.Wrap;
        stack.Children.Add(problem);
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.ActualTheme, Title = kind == MailAccount.AccountKind.ICloud ? "Add iCloud" : "Add Mail Account",
            Content = new ScrollViewer { Content = stack, MaxHeight = 560 }, PrimaryButtonText = "Add", CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary, IsPrimaryButtonEnabled = false,
        };
        void Check()
        {
            var address = email.Text.Trim();
            dialog.IsPrimaryButtonEnabled = address.Contains('@') && address.Contains('.') && password.Password.Length > 0;
        }
        email.TextChanged += (_, _) => Check();
        password.PasswordChanged += (_, _) => Check();
        dialog.PrimaryButtonClick += async (_, e) =>
        {
            // Checked (reading and sending) before it's kept; the dialog stays open with the reason if not.
            var deferral = e.GetDeferral();
            var account = MailAccount.New(kind, email.Text.Trim(), name.Text.Trim());
            if (kind == MailAccount.AccountKind.Other)
            {
                string T(TextBox? box) => box?.Text.Trim() ?? "";
                account = account with
                {
                    ImapHost = T(imapHost).Length > 0 ? T(imapHost) : account.ImapHost,
                    SmtpHost = T(smtpHost).Length > 0 ? T(smtpHost) : account.SmtpHost,
                    ImapPort = int.TryParse(T(imapPort), out var ip) ? ip : 993,
                    SmtpPort = int.TryParse(T(smtpPort), out var sp) ? sp : 587,
                    User = T(user).Length > 0 ? T(user) : null,
                };
            }
            problem.Foreground = Theme.Secondary;
            problem.Text = "Checking it signs in (reading and sending)…";
            dialog.IsPrimaryButtonEnabled = false;
            try
            {
                await store.AddAccountAsync(account, password.Password.Trim());
            }
            catch (Exception error)
            {
                problem.Foreground = Theme.Orange;
                problem.Text = error.Message;
                e.Cancel = true;
                Check();
            }
            deferral.Complete();
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) Go("account");
    }

    /// A new app password for an iCloud (or other) account, checked before it's kept.
    async Task ChangePasswordAsync(MailAccount account)
    {
        var stack = new StackPanel { Spacing = 10, Width = 400 };
        var password = new PasswordBox { Header = "New app password", PlaceholderText = account.Kind == MailAccount.AccountKind.Other ? "Password" : "xxxx-xxxx-xxxx-xxxx" };
        stack.Children.Add(Theme.Label(account.Email, 13, FontWeights.SemiBold));
        stack.Children.Add(password);
        var problem = Theme.Label("", 12, color: Theme.Orange);
        problem.TextWrapping = TextWrapping.Wrap;
        stack.Children.Add(problem);
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.ActualTheme, Title = "App Password", Content = stack,
            PrimaryButtonText = "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary, IsPrimaryButtonEnabled = false,
        };
        password.PasswordChanged += (_, _) => dialog.IsPrimaryButtonEnabled = password.Password.Trim().Length > 0;
        dialog.PrimaryButtonClick += async (_, e) =>
        {
            var deferral = e.GetDeferral();
            problem.Foreground = Theme.Secondary;
            problem.Text = "Checking…";
            try { await store.ChangePasswordAsync(password.Password.Trim(), account.Id); }
            catch (Exception error)
            {
                problem.Foreground = Theme.Orange;
                problem.Text = error.Message;
                e.Cancel = true;
            }
            deferral.Complete();
        };
        await dialog.ShowAsync();
        Go(current);
    }
}
