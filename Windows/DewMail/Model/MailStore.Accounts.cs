namespace DewMail.Model;

/// Several accounts: which is shown, their colours and names, adding and removing them, and which address and
/// signature an email starts from. As the Mac's MailStore "Accounts" section (without Focus filters).
public sealed partial class MailStore
{
    /// Which account's mail is shown: null for all of them together (All Inboxes), "" for the Google account, or
    /// another account's ID. Kept on this PC.
    public string? AccountFilter
    {
        get => accountFilter;
        set
        {
            accountFilter = value;
            Settings.Set("accountFilter", value);
            if (Selected is { } open && !Shows(open)) SelectedID = null;
            Notify();
        }
    }
    string? accountFilter = Settings.Get<string?>("accountFilter", null);

    /// Whether a conversation is in the account (or accounts) being shown.
    public bool Shows(MailThread thread) => ShowsAccount(thread.Id);

    /// Whether the account a conversation, draft or scheduled email (by its ID) is in is being shown.
    public bool ShowsAccount(string id) => accountFilter == null || accountFilter == MailAccount.Key(id);

    /// Drafts and scheduled emails in the accounts being shown.
    public List<DraftSummary> ShownDrafts => DraftList.Where(d => ShowsAccount(d.Id)).ToList();
    public List<ScheduledEmail> ShownScheduled => Scheduled.Where(s => ShowsAccount(s.Id)).ToList();

    /// The account an address of yours sends from ("" for the Google sign-in account's own addresses).
    public string AccountKeyOfAlias(string? address) =>
        address == null ? "" : OtherAccounts.FirstOrDefault(a => a.Email.Equals(address, StringComparison.OrdinalIgnoreCase))?.Id ?? "";

    /// A new email's From: the account you're looking at; else your default address.
    public Alias? NewEmailAlias
    {
        get
        {
            if (accountFilter is { } key)
            {
                var own = Aliases.Where(a => AccountKeyOfAlias(a.Id) == key).ToList();
                if ((own.FirstOrDefault(a => a.IsDefault) ?? own.FirstOrDefault()) is { } alias) return alias;
            }
            return DefaultAlias;
        }
    }

    /// The address a reply goes from: the one it came to, among the conversation's account's addresses; else that
    /// account's own.
    public Alias? ReplyAlias(MailThread thread, Message? message)
    {
        var key = MailAccount.Key(thread.Id);
        var own = Aliases.Where(a => AccountKeyOfAlias(a.Id) == key).ToList();
        var source = message ?? thread.Messages.LastOrDefault(m => !m.IsFromMe) ?? thread.Latest;
        var addressed = source.To.Concat(source.Cc ?? []).Append(source.From).Select(p => p.Email.ToLowerInvariant()).ToHashSet();
        return own.FirstOrDefault(a => addressed.Contains(a.Id)) ?? own.FirstOrDefault(a => a.IsDefault) ?? own.FirstOrDefault()
               ?? (key.Length == 0 ? DefaultAlias : null);
    }

    /// The signature to start an email from this address with: the main account's default (or an alias's own), or
    /// the other account's.
    public Guid? DefaultSignature(string? address)
    {
        if (address == null) return Signatures.DefaultID;
        if (OtherAccounts.Any(a => a.Email.Equals(address, StringComparison.OrdinalIgnoreCase))) return Signatures.DefaultIDForAccount(address);
        if (address.Equals(DefaultAlias?.Id, StringComparison.OrdinalIgnoreCase)) return Signatures.DefaultID;
        return Signatures.ForAddress(address)?.Id ?? Signatures.DefaultID;
    }

    /// The signatures to offer for an email from this address: its account's own (as on that account's page).
    public List<Signature> SignatureChoices(string? address)
    {
        var key = AccountKeyOfAlias(address);
        if (key.Length == 0) return Signatures.SignaturesFor(MainAddresses, isMain: true);
        return Signatures.SignaturesFor(new HashSet<string> { address!.ToLowerInvariant() }, isMain: false);
    }

    /// The main account's addresses (its sign-in and its "Send mail as" ones).
    public HashSet<string> MainAddresses =>
        Aliases.Where(a => AccountKeyOfAlias(a.Id).Length == 0).Select(a => a.Id).Append(Auth.Email?.ToLowerInvariant() ?? "")
            .Where(e => e.Length > 0).ToHashSet();

    /// An account's signatures (its Settings page): by its key ("" for the main one).
    public List<Signature> AccountSignatures(string key) =>
        key.Length == 0 ? Signatures.SignaturesFor(MainAddresses, true)
            : OtherAccounts.FirstOrDefault(a => a.Id == key) is { } account
                ? Signatures.SignaturesFor(new HashSet<string> { account.Email.ToLowerInvariant() }, false) : [];

    public Guid? AccountDefaultSignature(string key) =>
        key.Length == 0 ? Signatures.DefaultID
            : OtherAccounts.FirstOrDefault(a => a.Id == key) is { } account ? Signatures.DefaultIDForAccount(account.Email) : null;

    public void MakeDefaultSignature(Guid? id, string key)
    {
        if (key.Length == 0) Signatures.MakeDefault(id);
        else if (OtherAccounts.FirstOrDefault(a => a.Id == key) is { } account) Signatures.MakeDefault(id, account.Email);
        Notify();
    }

    /// More than one account, so lists mark which each conversation is in.
    public bool HasSeveralAccounts => OtherAccounts.Count > 0 && (Auth.IsSignedIn || SampleOnly || OtherAccounts.Count > 1);

    /// The main account shown (signed in, or sample mode's).
    bool ShowsMainAccount => Auth.IsSignedIn || SampleOnly;

    /// The accounts to switch between: the Google one ("") first, then the others.
    public List<(string Id, string Name, uint Color)> AccountChoices =>
        (ShowsMainAccount ? [("", MainAccountName, MailAccount.PrimaryColor)] : new List<(string, string, uint)>())
        .Concat(OtherAccounts.Select(a => (a.Id, a.Email, a.Color))).ToList();

    string MainAccountName => SampleOnly ? SampleMail.Me.Email : Auth.Email ?? "Google";

    /// The colour marking a conversation's account (null with just one account).
    public uint? AccountColor(string id)
    {
        if (!HasSeveralAccounts) return null;
        var key = MailAccount.Key(id);
        return key.Length == 0 ? MailAccount.PrimaryColor : OtherAccounts.FirstOrDefault(a => a.Id == key)?.Color;
    }

    /// An account's colour, by its key ("" for the main account).
    public uint AccountColorForKey(string key) =>
        key.Length == 0 ? MailAccount.PrimaryColor : OtherAccounts.FirstOrDefault(a => a.Id == key)?.Color ?? 0x8E8E93;

    public string AccountName(string? key)
    {
        if (key == null) return "All Inboxes";
        if (key.Length == 0) return MainAccountName;
        return OtherAccounts.FirstOrDefault(a => a.Id == key)?.Email ?? "Account";
    }

    /// What an account is called in errors ("Couldn't save the draft to iCloud").
    public string AccountTitle(string idOrKey)
    {
        var key = idOrKey.StartsWith('~') ? MailAccount.Key(idOrKey) : idOrKey;
        if (key.Length == 0) return "Gmail";
        return OtherAccounts.FirstOrDefault(a => a.Id == key) is { } account
            ? account.Kind is MailAccount.AccountKind.ICloud or MailAccount.AccountKind.Gmail ? account.KindName : account.Email
            : "the account";
    }

    /// An error, naming the account when there's more than one ("iCloud: …").
    string AccountError(string id, Exception error) =>
        HasSeveralAccounts ? $"{AccountName(MailAccount.Key(id))}: {error.Message}" : error.Message;

    public void SetColor(int index, string key)
    {
        if (key.Length == 0) MailAccount.PrimaryColorIndex = index;
        else SaveAccounts(OtherAccounts.Select(a => a.Id == key ? a with { ColorIndex = index } : a).ToList());
        Notify();
    }

    /// The name on emails from an account (not the Google ones: Gmail's own "Send mail as" name is used).
    public void SetName(string name, string key)
    {
        SaveAccounts(OtherAccounts.Select(a => a.Id == key ? a with { Name = name } : a).ToList());
        if (OtherAccounts.FirstOrDefault(a => a.Id == key) is { } account)
            Aliases = Aliases.Select(a => a.Id == account.Email.ToLowerInvariant() ? a with { Name = name } : a).ToList();
        Notify();
    }

    void SaveAccounts(List<MailAccount> list)
    {
        AccountList.Save(list);
        OtherAccounts = AccountList.Load();
        hub?.Reload();
    }

    /// Adds an account after checking its address and app password sign in (reading and sending). Throws why not.
    public async Task AddAccountAsync(MailAccount account, string password)
    {
        if (account.Email.Equals(Auth.Email, StringComparison.OrdinalIgnoreCase)
            || OtherAccounts.Any(a => a.Email.Equals(account.Email, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException($"{account.Email} is already in Dew Mail.");
        if (!SampleOnly) await ImapMailbox.CheckAsync(account, password);
        Keep(account, password);
    }

    /// A new app password for an iCloud (or other) account: checked first (reading and sending). Throws why not.
    public async Task ChangePasswordAsync(string password, string key)
    {
        if (OtherAccounts.FirstOrDefault(a => a.Id == key) is not { } account || account.Kind == MailAccount.AccountKind.Google) return;
        if (!SampleOnly) await ImapMailbox.CheckAsync(account, password);
        AccountSecrets.Write(key, password);
        hub?.Reload();   // reconnects with it
        hub?.Problems.Remove(key);
        _ = RefreshAsync();
    }

    /// Adds another Google account (a personal Gmail) with Google's sign-in, where you pick the account. Signing in to
    /// one that's already here just renews its sign-in.
    public async Task AddGoogleAccountAsync()
    {
        if (SampleOnly) throw new InvalidOperationException("Sample mode (--sample) doesn't sign in to Google.");
        var (email, token) = await GoogleAuth.SignInAnotherAsync();
        if (email.Equals(Auth.Email, StringComparison.OrdinalIgnoreCase)) throw new InvalidOperationException($"{email} is already in Dew Mail.");
        if (OtherAccounts.FirstOrDefault(a => a.Email.Equals(email, StringComparison.OrdinalIgnoreCase)) is { } existing)
        {
            if (existing.Kind != MailAccount.AccountKind.Google) throw new InvalidOperationException($"{email} is already in Dew Mail.");
            AccountSecrets.Write(existing.Id, token);
            AccountsChanged(force: true);
            return;
        }
        Keep(MailAccount.New(MailAccount.AccountKind.Google, email, ""), token);
    }

    /// Keeps a new account (its password or sign-in in Credential Manager) with the next free colour.
    void Keep(MailAccount account, string secret)
    {
        var used = OtherAccounts.Select(a => a.ColorIndex).Append(MailAccount.PrimaryColorIndex).ToHashSet();
        var color = Enumerable.Range(0, MailAccount.Palette.Length).FirstOrDefault(i => !used.Contains(i), OtherAccounts.Count);
        AccountSecrets.Write(account.Id, secret);
        var list = OtherAccounts.Where(a => !a.Email.Equals(account.Email, StringComparison.OrdinalIgnoreCase)).ToList();
        list.Add(account with { ColorIndex = color });
        AccountList.Save(list);
        AccountsChanged();
    }

    /// Removes an account from Dew Mail (nothing in the account itself changes).
    public void RemoveAccount(string id)
    {
        if (OtherAccounts.FirstOrDefault(a => a.Id == id) is not { } account) return;
        AccountList.Save(OtherAccounts.Where(a => a.Id != id).ToList());
        AccountSecrets.Delete(id);
        ImapMailbox.Forget(id);
        Aliases = Aliases.Where(a => a.Id != account.Email.ToLowerInvariant()).ToList();
        Settings.Set("aliases", Aliases);
        Threads.RemoveAll(t => MailAccount.Key(t.Id) == id);
        DraftList.RemoveAll(d => MailAccount.Key(d.Id) == id);
        if (accountFilter == id) AccountFilter = null;
        AccountsChanged();
        SaveCache();
        if (!IsSignedIn && !SampleOnly) { refreshLoop?.Cancel(); Threads = SampleMail.Threads(); }
        Notify();
    }

    /// The accounts list changed: connect to the new ones and fetch their mail.
    void AccountsChanged(bool force = false)
    {
        var list = AccountList.Load();
        var added = list.Where(a => OtherAccounts.All(o => o.Id != a.Id)).ToList();
        OtherAccounts = list;
        hub?.Reload();
        foreach (var account in list.Where(a => Aliases.All(x => x.Id != a.Email.ToLowerInvariant())))
            Aliases = [.. Aliases, new Alias(account.Email, account.Name, null, false)];
        if (accountFilter is { Length: > 0 } key && list.All(a => a.Id != key)) AccountFilter = null;
        Notify();
        if (!IsSignedIn) return;
        if (refreshLoop == null || refreshLoop.IsCancellationRequested)
        {
            if (!Auth.IsSignedIn && Threads.Any(t => MailAccount.Key(t.Id).Length == 0)) Threads = [];   // sample mail goes
            StartRefreshing();
        }
        else if (added.Count > 0 || force)
        {
            dispatcher.TryEnqueue(async () =>
            {
                await RefreshAsync();
                await LoadDraftsAsync();
                await RefreshAliasesAsync(quietly: true);
                Notify();
            });
        }
    }

    /// Accounts that couldn't be reached on the last refresh (one being down doesn't stop the others).
    public List<string> AccountProblems =>
        hub == null ? [] : hub.Problems.Select(p => $"{AccountName(p.Key)}: {p.Value}").Order().ToList();
}
